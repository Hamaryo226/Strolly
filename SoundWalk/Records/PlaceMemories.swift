import CoreLocation
import Foundation
import SoundWalkCore
import SwiftData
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

    private struct Spot: Sendable {
        let key: String
        let center: GeoPoint
        let trackID: String
        let title: String
        let artist: String
        let heardAt: Date
    }

    private var monitor: CLMonitor?
    private var eventsTask: Task<Void, Never>?
    private var spots: [String: Spot] = [:]
    private var lastRefresh = Date.distantPast
    private var container: ModelContainer?

    private static let monitorName = "placeMemories"
    private static let radius: CLLocationDistance = 120
    private static let maxRegions = 20
    private static let quietDays: TimeInterval = 7 * 24 * 3600
    private static let frequentDays = 15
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
            lastRefresh = .distantPast
            refresh()
            return true
        }
        UserDefaults.standard.set(false, forKey: Settings.key)
        eventsTask?.cancel()
        eventsTask = nil
        if let monitor {
            for id in await monitor.identifiers { await monitor.remove(id) }
        }
        monitor = nil
        return false
    }

    /// 前面に出たときに呼ぶ。今いる所の近くの場所を見張り直す（6時間に1回まで）
    func refresh() {
        guard Settings.isEnabled, Date().timeIntervalSince(lastRefresh) > 6 * 3600,
              let here = CLLocationManager().location, let context = container?.mainContext else { return }
        lastRefresh = Date()
        Task {
            await loadSpots(context: context)
            watchNearest(here)
        }
    }

    /// 今いる所の近くの場所（20km 以内の近い順）を見張る
    private func watchNearest(_ here: CLLocation) {
        let nearest = spots.values
            .map { ($0, here.distance(from: CLLocation(latitude: $0.center.latitude, longitude: $0.center.longitude))) }
            .filter { $0.1 < 20_000 }
            .sorted { $0.1 < $1.1 }
            .prefix(Self.maxRegions)
            .map(\.0)
        Task {
            guard let monitor = await ensureMonitor() else { return }
            let wanted = Set(nearest.map(\.key))
            for id in await monitor.identifiers where !wanted.contains(id) { await monitor.remove(id) }
            let existing = Set(await monitor.identifiers)
            for spot in nearest where !existing.contains(spot.key) {
                let condition = CLMonitor.CircularGeographicCondition(
                    center: CLLocationCoordinate2D(latitude: spot.center.latitude, longitude: spot.center.longitude),
                    radius: Self.radius)
                // 今その場所にいるなら、入ったことにしない（出てからまた入ったら知らせる）
                await monitor.add(condition, identifier: spot.key, assuming: .unsatisfied)
            }
        }
    }

    // MARK: - 見張り

    private func startMonitor() {
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            guard let monitor = await self?.ensureMonitor() else { return }
            do {
                for try await event in await monitor.events where event.state == .satisfied {
                    self?.entered(event.identifier)
                }
            } catch {}
        }
    }

    private func ensureMonitor() async -> CLMonitor? {
        if let monitor { return monitor }
        let created = await CLMonitor(Self.monitorName)
        monitor = created
        return created
    }

    private func entered(_ key: String) {
        guard Settings.isEnabled else { return }
        if spots.isEmpty, let context = container?.mainContext {
            Task {
                await loadSpots(context: context)
                if !spots.isEmpty { entered(key) }
            }
            return
        }
        guard let spot = spots[key] else { return }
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

    /// 曲を聴いた場所（1年以内）を升目でまとめる
    /// 過去1年の記録から、場所ごとに最後に聴いた曲を集める。
    /// ルートを読み解くのは重い（記録が何千曲もあると数秒かかる）ので、メインスレッドでは記録の生のデータを集めるだけにし、
    /// 読み解くのは裏で行う（前面に戻ったときに画面が固まらないように。長くスリープしたあとに開くと、ちょうどここを通る）
    private func loadSpots(context: ModelContext) async {
        let since = Date().addingTimeInterval(-365 * 24 * 3600)
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= since }))) ?? []
        let rows = plays.map { play in
            (routeData: play.routeData, trackID: play.trackID, title: play.title, artist: play.artist,
             heardAt: play.startedAt ?? play.observedAt)
        }
        let quietSince = Date().addingTimeInterval(-Self.quietDays)
        let frequentDays = Self.frequentDays
        spots = await Task.detached(priority: .utility) {
            var latest: [String: Spot] = [:]
            var days: [String: Set<Date>] = [:]
            let calendar = Calendar.current
            for row in rows {
                guard let middle = PlaceNames.middle(of: row.routeData) else { continue }
                // 約150mの升目
                let key = "\(Int((middle.latitude * 750).rounded())):\(Int((middle.longitude * 600).rounded()))"
                days[key, default: []].insert(calendar.startOfDay(for: row.heardAt))
                if let current = latest[key], current.heardAt >= row.heardAt { continue }
                latest[key] = Spot(key: key, center: middle, trackID: row.trackID, title: row.title,
                                   artist: row.artist, heardAt: row.heardAt)
            }
            return latest.filter { key, spot in
                spot.heardAt < quietSince && (days[key]?.count ?? 0) < frequentDays
            }
        }.value
    }
}
