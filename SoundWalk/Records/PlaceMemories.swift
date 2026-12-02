import CoreLocation
import Foundation
import SoundWalkCore
import SwiftData
import UIKit
import UserNotifications

/// 前に曲を聴いた場所に来たら、「前にここで聴いた曲」を知らせる（設定でオンにしたときだけ）。
///
/// iOS の場所の見張り（`CLMonitor`）に、今いる所の近くの「曲を聴いた場所」を20か所まで渡しておき、入ったら通知を出す。
/// 見張りは iOS がするので、電池はほとんど使わない（アプリが終了していても、入ったときに起こされる）。
/// - 場所は、曲のルートの真ん中の地点を約150mの升目でまとめたもの。いちばん最近そこで聴いた曲を知らせる
/// - 最近（7日以内）聴いた場所と、よく通る場所（15日以上聴いた所。家・通勤の道）は知らせない
/// - 同じ場所は1日に1回まで
/// - 通知を押すと、その曲をアプリの中で再生する
@MainActor
final class PlaceMemories {
    static let shared = PlaceMemories()

    enum Settings {
        static let key = "placeMemoriesEnabled"
        static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }
    }

    /// 通知の種類（「再生」のボタン付き）
    static let categoryID = "placeMemory"
    static let playActionID = "play"

    private var monitorTask: Task<CLMonitor, Never>?
    private var eventsTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var spotLoad: Task<PlaceMemoryCatalog?, Never>?
    private var catalog: PlaceMemoryCatalog?
    private var lastRefresh: (at: ContinuousClock.Instant, withoutCandidates: Bool)?
    private var container: ModelContainer?

    private static let monitorName = "placeMemories"
    private static let radius: CLLocationDistance = 120
    private static let maxRegions = 20
    private static let notifiedKey = "placeMemoriesNotified"

    /// 起動したときに呼ぶ（オンなら見張りの知らせを受け取り始める。アプリが終了していて場所で起こされたときも）
    func start(container: ModelContainer) {
        self.container = container
        registerCategory()
        guard Settings.isEnabled else { return }
        startMonitor()
    }

    /// 設定の切り替え。オンにするときは通知の許可を聞く
    func setEnabled(_ enabled: Bool) async -> Bool {
        if enabled {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return false }
            UserDefaults.standard.set(true, forKey: Settings.key)
            startMonitor()
            lastRefresh = nil
            refresh()
            return true
        }
        UserDefaults.standard.set(false, forKey: Settings.key)
        let events = eventsTask
        events?.cancel()
        let refresh = refreshTask
        refreshTask?.cancel()
        refreshTask = nil
        spotLoad?.cancel()
        spotLoad = nil
        catalog = nil
        // 追加中の監視があれば、それが止まってから監視を解除する。
        await refresh?.value
        await events?.value
        if let monitor = await monitorTask?.value {
            for id in await monitor.identifiers {
                guard !Settings.isEnabled else { return true }
                await monitor.remove(id)
            }
        }
        return Settings.isEnabled
    }

    /// 前面に出たときに呼ぶ。今いる所の近くの場所を見張り直す（6時間に1回まで）
    func refresh() {
        guard Settings.isEnabled else { return }
        startMonitor()
        guard refreshTask == nil,
              UIApplication.shared.applicationState == .active else { return }
        if let lastRefresh, lastRefresh.at.duration(to: .now) <= .seconds(6 * 3600),
           !lastRefresh.withoutCandidates || currentCatalog?.spots.isEmpty == true { return }
        guard HomePresence.shared.canRequestFix else { return }
        refreshTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.refreshTask = nil } }
            guard let catalog = await self.loadSpots(), !Task.isCancelled, Settings.isEnabled else { return }
            let nearest: [NearbySpot]
            if catalog.spots.isEmpty {
                nearest = []
            } else {
                guard UIApplication.shared.applicationState == .active,
                      let here = await HomePresence.shared.recentFix(), !Task.isCancelled, self.isCurrent(catalog) else { return }
                nearest = await self.nearestSpots(to: here.coordinate, in: catalog)
            }
            if await self.updateMonitor(with: nearest, catalog: catalog) {
                self.lastRefresh = (.now, catalog.spots.isEmpty)
            }
        }
    }

    private typealias NearbySpot = (spot: PlaceMemoryCatalog.Spot, distance: CLLocationDistance)

    /// 今いる所の近くの場所を20km以内から近い順に選ぶ。
    private func nearestSpots(to coordinate: CLLocationCoordinate2D, in catalog: PlaceMemoryCatalog) async -> [NearbySpot] {
        let maximum = Self.maxRegions
        let search = Task.detached(priority: .utility) {
            let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let nearby = catalog.spots.values
                .compactMap { spot -> NearbySpot? in
                    guard !Task.isCancelled else { return nil }
                    let distance = here.distance(from: CLLocation(latitude: spot.center.latitude, longitude: spot.center.longitude))
                    return distance < 20_000 ? (spot, distance) : nil
                }
                .sorted { $0.distance < $1.distance }
            return Array(nearby.prefix(maximum))
        }
        return await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
    }

    private func updateMonitor(with nearest: [NearbySpot], catalog: PlaceMemoryCatalog) async -> Bool {
        guard !Task.isCancelled, Settings.isEnabled else { return false }
        let monitor = await ensureMonitor()
        let wanted = Set(nearest.map { $0.spot.key })
        let existing = Set(await monitor.identifiers)
        guard !Task.isCancelled, Settings.isEnabled, isCurrent(catalog) else { return false }
        for id in existing where !wanted.contains(id) {
            guard !Task.isCancelled, Settings.isEnabled else { return false }
            await monitor.remove(id)
        }
        for (spot, distance) in nearest where !existing.contains(spot.key) {
            guard !Task.isCancelled, Settings.isEnabled, isCurrent(catalog) else { return false }
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: spot.center.latitude, longitude: spot.center.longitude),
                radius: Self.radius)
            // 今その場所にいるなら、入ったことにしない（出てからまた入ったら知らせる）
            await monitor.add(condition, identifier: spot.key, assuming: distance <= Self.radius ? .satisfied : .unsatisfied)
        }
        return !Task.isCancelled && Settings.isEnabled && isCurrent(catalog)
    }

    // MARK: - 見張り

    private func startMonitor() {
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            defer {
                self?.eventsTask = nil
                if Task.isCancelled, Settings.isEnabled { self?.startMonitor() }
            }
            guard let monitor = await self?.ensureMonitor(), !Task.isCancelled else { return }
            do {
                for try await event in await monitor.events where event.state == .satisfied {
                    self?.entered(event.identifier)
                }
            } catch {}
        }
    }

    private func ensureMonitor() async -> CLMonitor {
        if let monitorTask { return await monitorTask.value }
        // 初期化中に監視の更新とイベント受信が重なっても、同じ名前の監視を二重に開かない。
        let opening = Task { await CLMonitor(Self.monitorName) }
        monitorTask = opening
        return await opening.value
    }

    private func entered(_ key: String) {
        guard Settings.isEnabled else { return }
        if let catalog = currentCatalog {
            notify(at: key, in: catalog)
            return
        }
        Task { [weak self] in
            guard let self, let catalog = await self.loadSpots(), Settings.isEnabled else { return }
            self.notify(at: key, in: catalog)
        }
    }

    private func notify(at key: String, in catalog: PlaceMemoryCatalog) {
        guard Settings.isEnabled, isCurrent(catalog), let spot = catalog.spots[key] else { return }
        var notified = UserDefaults.standard.dictionary(forKey: Self.notifiedKey) as? [String: Double] ?? [:]
        let now = Date().timeIntervalSince1970
        if let last = notified[key], now - last < 24 * 3600 { return }
        notified[key] = now
        UserDefaults.standard.set(notified.filter { now - $0.value < 7 * 24 * 3600 }, forKey: Self.notifiedKey)

        let content = UNMutableNotificationContent()
        content.title = "前にここで聴いた曲"
        content.body = "\(spot.title) — \(spot.artist)（\(spot.heardAt.formatted(.dateTime.year().month().day()))）"
        content.categoryIdentifier = Self.categoryID
        content.userInfo = ["trackID": spot.trackID]
        content.sound = nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "placeMemory-\(key)", content: content,
                                                                     trigger: nil))
        AppEventLog.record("placeMemory", spot.title)
    }

    private func registerCategory() {
        let play = UNNotificationAction(identifier: Self.playActionID, title: "再生", options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryID, actions: [play], intentIdentifiers: []),
        ])
    }

    // MARK: - 場所

    private var currentCatalog: PlaceMemoryCatalog? {
        guard let catalog, isCurrent(catalog) else { return nil }
        return catalog
    }

    private func isCurrent(_ catalog: PlaceMemoryCatalog) -> Bool {
        catalog.isCurrent(historyVersion: RecordChanges.shared.version, calendar: .current, now: .now)
    }

    private func loadSpots() async -> PlaceMemoryCatalog? {
        guard Settings.isEnabled, let container else { return nil }
        if let currentCatalog { return currentCatalog }
        if let spotLoad { return await spotLoad.value }
        let load = Task(priority: .utility) { [weak self] () -> PlaceMemoryCatalog? in
            guard let self else { return nil }
            defer { if !Task.isCancelled { self.spotLoad = nil } }
            // 読み込み中に記録が変わったら、一度だけ読み直す。
            for _ in 0..<2 {
                guard !Task.isCancelled, Settings.isEnabled else { return nil }
                let version = RecordChanges.shared.version
                let calendar = Calendar.current
                let now = Date()
                let previous = self.catalog
                let changedIDs = previous.flatMap { RecordChanges.shared.playIDsChanged(after: $0.historyVersion) }
                let worker = Task.detached(priority: .utility) {
                    try PlaceMemoryCatalog.read(in: container, historyVersion: version, now: now, calendar: calendar,
                                                previous: previous, changedIDs: changedIDs)
                }
                let result = await withTaskCancellationHandler(operation: { try? await worker.value },
                                                               onCancel: { worker.cancel() })
                guard !Task.isCancelled, Settings.isEnabled, let result else { return nil }
                if self.isCurrent(result) {
                    self.catalog = result
                    return result
                }
            }
            return nil
        }
        spotLoad = load
        return await load.value
    }
}
