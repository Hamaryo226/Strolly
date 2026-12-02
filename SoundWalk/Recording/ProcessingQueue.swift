import Foundation
import SoundWalkCore
import SwiftData

/// 完走が確定した再生（pending）を位置情報と突き合わせ、ルートを切り出して processed にする。
///
/// 処理を始めるタイミング:
/// 1. 曲の終了時刻より後の位置サンプルが届いた（＝終了地点が補間で求まる）
/// 2. 届かないまま `maxWait` 秒経った（静止中は位置更新が止まるため）→ 手元のサンプルで処理
/// 3. 記録を終了した（これ以上サンプルは増えない）
///
/// processed になった再生は、すぐGPSのままのルートでマップに出し、続けて道沿い補正を1件ずつ行う。
/// 補正が終わったものからマップのルートが置き換わる。
@MainActor
final class ProcessingQueue {
    var maxWait: TimeInterval = 30
    /// ルートを作る前に、到着済みの位置サンプルを同じストアに反映させる。
    var prepareLocationInputs: (() async throws -> Void)?

    private let context: ModelContext
    private let slicer: RouteSlicer
    private let roadMatcher: RoadMatcher
    private let transitMatcher: TransitMatcher
    private let railProvider: any RailNetworkProvider
    private let legRouter: any LegRouter
    private let motionHistory: MotionHistory
    private var waiting: [UUID: Waiting] = [:]
    /// 歩数を読んでいる最中の再生（同じ再生を二重に処理しない）
    private var processing: Set<UUID> = []
    private var latestLocationAt: [UUID: Date] = [:]
    private var roadQueue: ArraySlice<PersistentIdentifier> = []
    private var queuedRoadMatches: Set<PersistentIdentifier> = []
    private var activeRoadBatch: Set<PersistentIdentifier> = []
    private var matchingGeneration = 0
    private var roadScan: Task<Void, Never>?
    private var roadWorker: Task<Void, Never>?
    private var activeRouteMatch: Task<RouteMatchingWork.SaveResult, Never>?
    private var pendingRouteChanges = RouteMaintenance(rawValue: UserDefaults.standard.integer(forKey: RouteMaintenance.pendingKey))
    private var pendingRouteMigrations: Set<String> = []
    private var routeMaintenance: Task<Void, Never>?

    private struct Waiting {
        let sessionID: UUID
        let endedAt: Date
        let timeout: Task<Void, Never>
    }

    init(context: ModelContext, slicer: RouteSlicer = RouteSlicer(),
         roadMatcher: RoadMatcher = RoadMatcher(), legRouter: any LegRouter = MapKitLegRouter(),
         railProvider: any RailNetworkProvider = BundledRailProvider.shared,
         motionHistory: MotionHistory = MotionHistory()) {
        self.context = context
        self.motionHistory = motionHistory
        self.slicer = slicer
        self.roadMatcher = roadMatcher
        self.transitMatcher = TransitMatcher(roadMatcher: roadMatcher)
        self.railProvider = railProvider
        self.legRouter = legRouter
    }

    /// 完走が確定した再生を登録する
    func enqueue(playID: UUID) {
        guard let play = fetchPlay(playID), play.status == .pending, let endedAt = play.endedAt else { return }
        // 補完した・あとから確かめた再生は過去のものなので、手元のサンプルですぐ処理する
        guard !play.isEstimated, !play.isRecovered, let sessionID = play.owningSessionID else {
            process(playID)
            return
        }

        if let latest = latestLocationAt[sessionID], latest >= endedAt {
            process(playID)
            return
        }
        let wait = maxWait
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.process(playID)
        }
        waiting[playID] = Waiting(sessionID: sessionID, endedAt: endedAt, timeout: timeout)
    }

    /// 位置サンプルを保存するたびに呼ぶ
    func locationRecorded(at timestamp: Date, sessionID: UUID) {
        if let latest = latestLocationAt[sessionID], latest >= timestamp { return }
        latestLocationAt[sessionID] = timestamp
        let ready = waiting.filter { $0.value.sessionID == sessionID && $0.value.endedAt <= timestamp }.map(\.key)
        for id in ready { process(id) }
    }

    /// 記録終了時に呼ぶ。待機中のものを即処理する
    func flush(sessionID: UUID) {
        let targets = waiting.filter { $0.value.sessionID == sessionID }.map(\.key)
        for id in targets { process(id) }
        latestLocationAt[sessionID] = nil
    }

    /// 起動時に呼ぶ。強制終了などで取り残された再生を片付ける
    func recoverLeftovers(locationsRestored: Bool) -> Task<Void, Never> {
        let checkedAt = Date()
        let retriedThrough = UserDefaults.standard.object(forKey: Self.noCoverageRetriedKey) as? Date ?? .distantPast
        let retrySince = locationsRestored ? max(checkedAt.addingTimeInterval(-Self.noCoverageRetryWindow), retriedThrough) : nil
        let container = context.container
        let noCoverage = Self.noCoverageReason
        let worker = Task.detached(priority: .utility) {
            try InterruptedRecordingRecovery.recover(in: container, retrySince: retrySince, noCoverage: noCoverage)
        }
        let recovery = Task(priority: .utility) { [weak self] in
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .success(let recovered):
                if let error = recovered.saveError { AppEventLog.record("recordingRecoverySave", error) }
                else if locationsRestored { UserDefaults.standard.set(checkedAt, forKey: Self.noCoverageRetriedKey) }
                if recovered.didChangeRecords {
                    RecordChanges.shared.changed(widgetPlayIDs: [], mapPlayIDs: [])
                    RecordChanges.shared.playHistoryChanged()
                }
                self.processSavedPlays(recovered.pendingPlayIDs, defersMissingLocations: !locationsRestored)
            case .failure(let error):
                AppEventLog.record("recordingRecoverySave", error.localizedDescription)
            }
        }
        prepareRouteMigrations()
        enqueueUnmatchedRoutes()
        return recovery
    }

    /// 位置が保存済みの曲を順に処理する。処理中の記録セッションには触れない。
    func processSavedPlays(_ ids: [UUID], defersMissingLocations: Bool = false) {
        guard !ids.isEmpty else { return }
        Task(priority: .utility) { [weak self] in
            for id in ids {
                guard !Task.isCancelled, let self else { return }
                await self.processNow(id, defersMissingLocations: defersMissingLocations)
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
    }

    /// 歩数・動きの種類を補正に使うかの切り替え。使ったルート・使えるルートを補正し直す
    func setMotionMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: MotionSettings.key)
        scheduleRouteMaintenance(enabled ? [.rematchWithStoredMotion, .rematchWithRecentMotion] : .rematchWithStoredMotion)
    }

    /// 動きと運動の許可が出たとき
    func motionAuthorizationChanged() {
        if MotionHistory.isEnabled, !UserDefaults.standard.bool(forKey: "motionRematchDone") {
            scheduleRouteMaintenance(.rematchWithRecentMotion, migrations: ["motionRematchDone"])
        } else {
            matchingGeneration &+= 1
            activeRouteMatch?.cancel()
        }
        enqueueUnmatchedRoutes()
    }

    // MARK: - 処理本体

    private static let routeSlicingQueue = DispatchQueue(label: "soundwalk.route-slicing", qos: .utility)

    private struct RouteInput: Equatable, Sendable {
        let start: Date
        let end: Date
        let sessionID: UUID?
        let holdsPosition: Bool
        let runsData: Data?

        @MainActor init?(_ play: TrackPlayRecord) {
            guard let start = play.startedAt, let end = play.endedAt else { return nil }
            let sessionID = play.owningSessionID
            guard play.isEstimated || sessionID != nil else { return nil }
            self.start = start
            self.end = end
            self.sessionID = sessionID
            holdsPosition = !play.isEstimated && !play.isRecovered && sessionID != nil
            runsData = play.runsData
        }
    }

    private struct CalculatedRoute: Sendable {
        let data: Data?
        let distance: Double
        let bounds: (southWest: GeoPoint, northEast: GeoPoint)?
        let motionData: Data?
    }

    private enum RouteCalculationError: Error { case flight, motionWindowChanged }

    func process(_ playID: UUID, defersMissingLocations: Bool = false) {
        Task { [weak self] in await self?.processNow(playID, defersMissingLocations: defersMissingLocations) }
    }

    /// 1曲を処理し終えるまで待つ（起動時の処理し直しで、1曲ずつ順に進めるため）
    private func processNow(_ playID: UUID, defersMissingLocations: Bool) async {
        waiting.removeValue(forKey: playID)?.timeout.cancel()
        guard !processing.contains(playID),
              let play = fetchPlay(playID), play.status == .pending else { return }
        let input = RouteInput(play)
        // 先にその時間帯の歩数と動きの種類を読む（iPhone に記録が残っていれば。読めなければ nil）
        processing.insert(playID)
        var needsRecalculation = false
        defer {
            processing.remove(playID)
            if needsRecalculation { process(playID, defersMissingLocations: defersMissingLocations) }
        }
        let motion: MotionTimeline?
        let motionStepStart: Date?
        if let input, MotionHistory.isEnabled {
            let start = input.holdsPosition ? input.start : input.start.addingTimeInterval(-RouteLocationSamples.recoveryLookback)
            if !input.holdsPosition, MotionHistory.canReadSteps, Date().timeIntervalSince(start) < MotionHistory.retention {
                motionStepStart = await recoveryMotionStepStart(for: input)
            } else {
                motionStepStart = nil
            }
            motion = await motionHistory.timeline(from: start, to: input.end, stepStart: motionStepStart)
        } else {
            motion = nil
            motionStepStart = nil
        }
        do {
            try await prepareLocationInputs?()
        } catch {
            // 未保存の位置で判定せず、書き込みを再試行する。
            Task(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.process(playID, defersMissingLocations: defersMissingLocations)
            }
            return
        }
        needsRecalculation = await calculateAndSaveRoute(playID, expectedInput: input, motion: motion,
                                                         motionStepStart: motionStepStart,
                                                         defersMissingLocations: defersMissingLocations)
    }

    private func recoveryMotionStepStart(for input: RouteInput) async -> Date? {
        let container = context.container
        let maxEdgeGap = slicer.maxEdgeGap
        let matchingContext = transitMatcher.config.contextWindow
        return await Task.detached(priority: .utility) { () -> Date? in
            // 再生区間が開始時刻より前にある旧データでは、従来の範囲を読む。
            guard let data = input.runsData, let runs = try? JSONDecoder().decode([PlayRun].self, from: data),
                  !runs.isEmpty, runs.allSatisfy({ $0.wallStart >= input.start && $0.wallEnd >= $0.wallStart }) else { return nil }
            return try? RouteLocationSamples.recoveryStepStart(at: input.start, maxEdgeGap: maxEdgeGap,
                                                               matchingContext: matchingContext, in: ModelContext(container))
        }.value
    }

    /// true のときは入力が変わったので、処理中の印を外してからもう一度計算する。
    private func calculateAndSaveRoute(_ playID: UUID, expectedInput: RouteInput?, motion: MotionTimeline?,
                                       motionStepStart: Date?, defersMissingLocations: Bool) async -> Bool {
        guard let play = fetchPlay(playID), play.status == .pending else { return false }
        guard let input = RouteInput(play) else {
            markFailed(play, "再生情報が不完全です")
            return false
        }
        // 歩数を待つ間に再生区間が変わったら、同じ時間帯の歩数を読み直す。
        guard input == expectedInput else { return true }

        let container = context.container
        let slicer = slicer
        let deletions = RecordChanges.shared.deletions
        let result: Result<CalculatedRoute, Error> = await withCheckedContinuation { continuation in
            Self.routeSlicingQueue.async {
                continuation.resume(returning: Result {
                    try Self.calculateRoute(for: input, motion: motion, motionStepStart: motionStepStart,
                                            slicer: slicer, in: container)
                })
            }
        }
        guard !Task.isCancelled, let play = fetchPlay(playID), play.status == .pending else { return false }
        // 切り出し中に位置や記録を消した場合は、消す前のルートを保存しない。
        guard deletions == RecordChanges.shared.deletions, RouteInput(play) == input else {
            return true
        }

        do {
            let route = try result.get()
            play.motionData = route.motionData
            play.status = .processed
            play.processedAt = Date()
            play.failureReason = nil
            play.rawRoute = nil
            play.roadMatch = nil
            play.roadMatchedAt = nil
            play.storeRoute(route.data, distance: route.distance, bounds: route.bounds)
            play.railStretchCount = 0
            play.railChecked = false
            let saved = save()
            let changedIDs: Set<UUID>? = saved ? [playID] : nil
            RecordChanges.shared.changed(widgetPlayIDs: changedIDs, mapPlayIDs: changedIDs)
            SpotlightIndexer.recordCompleted(playID)
            if saved { enqueueRoadMatch(play.persistentModelID) }
        } catch RouteCalculationError.motionWindowChanged {
            return true
        } catch RouteSliceError.noLocationCoverage {
            // 追記ファイルが読めなかった起動では、位置が戻るまで再生を処理待ちとして残す。
            if !defersMissingLocations { markFailed(play, Self.noCoverageReason) }
        } catch RouteCalculationError.flight {
            markFailed(play, Self.flightReason)
        } catch {
            markFailed(play, error.localizedDescription)
        }
        return false
    }

    private nonisolated static func calculateRoute(for input: RouteInput, motion: MotionTimeline?, motionStepStart: Date?,
                                                    slicer: RouteSlicer, in container: ModelContainer) throws -> CalculatedRoute {
        let context = ModelContext(container)
        let start = input.start, end = input.end
        let from = start.addingTimeInterval(-slicer.maxEdgeGap)
        let to = end.addingTimeInterval(slicer.maxEdgeGap)
        let order = [SortDescriptor(\LocationSample.timestamp)]
        let coordinates: [PartialKeyPath<LocationSample>] = [\.timestamp, \.latitude, \.longitude]
        let runs = input.runsData.flatMap { try? JSONDecoder().decode([PlayRun].self, from: $0) } ?? []
        var samples: [TimedCoordinate] = []
        var holdsPosition = input.holdsPosition
        if let sessionID = input.sessionID, holdsPosition {
            samples = try RouteLocationSamples.read(sessionID: sessionID, start: start, end: end, runs: runs,
                                                    maxEdgeGap: slicer.maxEdgeGap, in: context)
        } else {
            var descriptor = FetchDescriptor<LocationSample>(
                predicate: #Predicate { $0.timestamp >= from && $0.timestamp <= to }, sortBy: order)
            descriptor.propertiesToFetch = coordinates
            try context.enumerate(descriptor) { samples.append($0.timedCoordinate) }
        }

        // 復元した再生は、動きの記録でずっと止まっていたと分かる場合に、最後に分かっていた位置を使う。
        if !holdsPosition, motion != nil || motionStepStart != nil, samples.first.map({ $0.timestamp > start }) ?? true,
           let anchor = try RouteLocationSamples.recoveryAnchor(before: start, in: context) {
            // 位置の保存・削除で計画より古い地点が必要になったときは、その区間の歩数も読み直す。
            if let motionStepStart, anchor.timestamp < motionStepStart { throw RouteCalculationError.motionWindowChanged }
            if motion?.isStill(from: anchor.timestamp, to: end) == true {
                samples.insert(anchor, at: 0)
                holdsPosition = true
            }
        }
        let route = try slicer.slice(runs: runs, locations: samples, holdsPosition: holdsPosition)
        let distance = route.distanceMeters
        let seconds = route.segments.reduce(0) { $0 + $1.wallEnd.timeIntervalSince($1.wallStart) }
        if seconds > 0, distance / seconds > Self.flightSpeed { throw RouteCalculationError.flight }
        let encoder = JSONEncoder()
        let data = try? encoder.encode(route)
        return CalculatedRoute(data: data, distance: distance, bounds: data == nil ? nil : route.bounds,
                               motionData: motion.flatMap { try? encoder.encode($0) })
    }

    // MARK: - 道沿い補正

    private func enqueueRoadMatch(_ recordID: PersistentIdentifier) {
        guard RoadMatchingSettings.isEnabled, queuedRoadMatches.insert(recordID).inserted else { return }
        roadQueue.append(recordID)
        startRoadWorker()
    }

    private func startRoadWorker() {
        guard pendingRouteChanges.isEmpty, roadWorker == nil, !roadQueue.isEmpty else { return }
        roadWorker = Task(priority: .utility) { [weak self] in await self?.drainRoadQueue() }
    }

    /// 設定の切り替え。オフにしたらGPSのままのルートに戻し、オンにしたら未補正のものを補正する
    func setRoadMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: RoadMatchingSettings.key)
        if enabled {
            enqueueUnmatchedRoutes()
            return
        }
        scheduleRouteMaintenance(.restoreGPS)
    }

    /// 電車の区間を線路に合わせるかの切り替え。オンにしたら電車らしい区間のあるルートを見分け直し、
    /// オフにしたら線路に合わせたルートを道沿いの補正だけでやり直す
    func setRailMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: RailMatchingSettings.key)
        scheduleRouteMaintenance(enabled ? .recheckRails : .removeRailMatches)
    }

    private func scheduleRouteMaintenance(_ changes: RouteMaintenance, migrations: Set<String> = []) {
        matchingGeneration &+= 1
        pendingRouteChanges.formUnion(changes)
        pendingRouteMigrations.formUnion(migrations)
        UserDefaults.standard.set(pendingRouteChanges.rawValue, forKey: RouteMaintenance.pendingKey)
        roadScan?.cancel()
        roadScan = nil
        activeRouteMatch?.cancel()
        // 更新後に新しい順で候補を読んで、変更したルートを古い待ち行列の末尾に残さない。
        roadQueue.removeAll()
        queuedRoadMatches.removeAll()
        startRouteMaintenance()
    }

    private func startRouteMaintenance() {
        guard routeMaintenance == nil, !pendingRouteChanges.isEmpty else { return }
        let container = context.container
        let activeMatch = activeRouteMatch
        routeMaintenance = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            // A canceled correction may already be saving. Apply the new settings after that write.
            _ = await activeMatch?.value
            var retryDelay: Duration = .seconds(5)
            while !self.pendingRouteChanges.isEmpty {
                let changes = self.pendingRouteChanges
                do {
                    let saved = try await Task.detached(priority: .utility) { try changes.apply(in: container) }.value
                    saved.publish(to: .shared)
                    // 補正を止めている間の要求は、同じ更新なら今回の保存で満たせる。
                    guard changes == self.pendingRouteChanges else { continue }
                    let defaults = UserDefaults.standard
                    for key in self.pendingRouteMigrations { defaults.set(true, forKey: key) }
                    self.pendingRouteMigrations.removeAll()
                    self.pendingRouteChanges = []
                    defaults.removeObject(forKey: RouteMaintenance.pendingKey)
                } catch {
                    // 途中まで保存できていた分も画面に知らせ、残りを再試行する。
                    RecordChanges.shared.changed()
                    if changes.contains(.restoreGPS) { RecordChanges.shared.playHistoryChanged() }
                    AppEventLog.record("routeMaintenanceRetry", error.localizedDescription)
                    try? await Task.sleep(for: retryDelay)
                    retryDelay = min(retryDelay * 2, .seconds(60))
                }
            }
            self.routeMaintenance = nil
            self.enqueueUnmatchedRoutes()
            self.startRoadWorker()
        }
    }

    private func enqueueUnmatchedRoutes() {
        roadScan?.cancel()
        roadScan = nil
        guard pendingRouteChanges.isEmpty, RoadMatchingSettings.isEnabled else { return }
        let container = context.container
        let generation = matchingGeneration
        let checksRails = RailMatchingSettings.isEnabled
        let scan = Task.detached(priority: .utility) {
            try RouteMatchingWork.candidateIDs(in: container, checksRails: checksRails)
        }
        roadScan = Task(priority: .utility) { [weak self] in
            let ids = await withTaskCancellationHandler(operation: { try? await scan.value },
                                                        onCancel: { scan.cancel() })
            guard !Task.isCancelled, let self else { return }
            self.roadScan = nil
            guard generation == self.matchingGeneration, RoadMatchingSettings.isEnabled, let ids else { return }
            for id in ids where !self.activeRoadBatch.contains(id) && self.queuedRoadMatches.insert(id).inserted {
                self.roadQueue.append(id)
            }
            self.startRoadWorker()
        }
    }

    private func drainRoadQueue() async {
        var railsUnavailable = false
        while pendingRouteChanges.isEmpty, RoadMatchingSettings.isEnabled, !roadQueue.isEmpty {
            let generation = matchingGeneration
            let deletions = RecordChanges.shared.deletions
            // 経路データを保持するのは、次に補正する少数の記録だけ。
            let ids = Array(roadQueue.prefix(16))
            roadQueue.removeFirst(ids.count)
            queuedRoadMatches.subtract(ids)
            activeRoadBatch = Set(ids)
            if roadQueue.startIndex >= max(1024, roadQueue.count) {
                roadQueue = ArraySlice(Array(roadQueue))
            }
            let container = context.container
            var inputs = (try? await Task.detached(priority: .utility) {
                try RouteMatchingWork.readInputs(ids, in: container)
            }.value) ?? [:]

            for (index, recordID) in ids.enumerated() {
                guard canSaveRouteMatch(generation: generation, deletions: deletions) else {
                    requeueRoadMatches(ids[index...])
                    break
                }
                defer { activeRoadBatch.remove(recordID) }
                // 入力を読んだ後に同じ記録の更新が届いたら、再登録された処理に任せる。
                guard let input = inputs.removeValue(forKey: recordID), !queuedRoadMatches.contains(recordID) else { continue }
                let result = await matchRoute(recordID, input: input, generation: generation, deletions: deletions)
                guard canSaveRouteMatch(generation: generation, deletions: deletions) else {
                    requeueRoadMatches(ids[index...])
                    break
                }
                switch result {
                case .unchanged: break
                case .stale: enqueueRoadMatch(recordID)
                case let .corrected(distanceChanged, unavailable):
                    railsUnavailable = railsUnavailable || unavailable
                    let playID = input.playID
                    let distancePlayIDs: Set<UUID> = distanceChanged ? [playID] : []
                    RecordChanges.shared.changed(widgetPlayIDs: distancePlayIDs, mapPlayIDs: [playID],
                                                 summaries: .plays(distancePlayIDs))
                    if distanceChanged { RecordChanges.shared.playHistoryChanged([playID]) }
                }
            }
            activeRoadBatch.removeAll()
        }
        if roadQueue.isEmpty { roadQueue = [] }
        roadWorker = nil
        if railsUnavailable { retryRails() }
    }

    private func requeueRoadMatches(_ ids: ArraySlice<PersistentIdentifier>) {
        // 設定の移行中は、移行後の候補走査が新しい順序と内容を決める。
        guard pendingRouteChanges.isEmpty, RoadMatchingSettings.isEnabled else { return }
        let retry = ids.filter { queuedRoadMatches.insert($0).inserted }
        if !retry.isEmpty { roadQueue = (retry + roadQueue)[...] }
    }

    private func matchRoute(_ recordID: PersistentIdentifier, input: RouteMatchingWork.Input, generation: Int,
                            deletions: Int) async -> RouteMatchingWork.SaveResult {
        let container = context.container
        let motion = MotionHistory.isEnabled ? motionHistory : nil
        let rails = RailMatchingSettings.isEnabled ? railProvider : nil
        let (transit, roads, router) = (transitMatcher, roadMatcher, legRouter)
        let match = Task.detached(priority: .utility) { [weak self] () -> RouteMatchingWork.SaveResult in
            guard let prepared = await RouteMatchingWork.prepare(
                input: input, in: container, motionHistory: motion, transitMatcher: transit,
                roadMatcher: roads, rails: rails, router: router
            ), await self?.canSaveRouteMatch(generation: generation, deletions: deletions) == true
            else { return .unchanged }
            return prepared.save(recordID: recordID, in: container)
        }
        activeRouteMatch = match
        let result = await match.value
        activeRouteMatch = nil
        return result
    }

    private func canSaveRouteMatch(generation: Int, deletions: Int) -> Bool {
        generation == matchingGeneration && deletions == RecordChanges.shared.deletions && RoadMatchingSettings.isEnabled
    }

    private var railRetryTask: Task<Void, Never>?
    /// 線路を読めなかった曲を見分け直すまでの間（公開のサーバーが混んでいた。続けて断られると、もっと待つ）
    private static let railRetryDelay: Duration = .seconds(5 * 60)

    /// 線路を読めなかった曲を、しばらく待ってから見分け直す（電車に乗っている間に混んでいても、その日のうちに直す）
    private func retryRails() {
        guard railRetryTask == nil else { return }
        railRetryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.railRetryDelay)
            guard let self else { return }
            self.railRetryTask = nil
            if RailMatchingSettings.isEnabled { self.enqueueUnmatchedRoutes() }
        }
    }

    /// 以前の補正方式からの移行をまとめ、同じ条件の走査を繰り返さない。
    private func prepareRouteMigrations() {
        let candidates: [(key: String, change: RouteMaintenance, enabled: Bool)] = [
            ("sparseRouteRematchDone", .rematchSparseRoutes, true),
            ("motionRematchDone", .rematchWithRecentMotion, MotionHistory.isEnabled),
            ("boundaryRematchDone", .rematchRecentRoutes, RoadMatchingSettings.isEnabled),
            ("stillnessRematchDone", .rematchRecentRoutes, RoadMatchingSettings.isEnabled),
            ("railRecheckV2Done", .recheckRails, RailMatchingSettings.isEnabled),
            ("railRecheckStationsDone", .recheckRails, RailMatchingSettings.isEnabled),
            ("railRecheckGapsDone", .recheckRails, RailMatchingSettings.isEnabled),
        ]
        let missing = candidates.filter { $0.enabled && !UserDefaults.standard.bool(forKey: $0.key) }
        if missing.isEmpty {
            startRouteMaintenance()  // 前回の起動中に中断した設定変更。
        } else {
            let changes = missing.reduce(into: RouteMaintenance()) { $0.formUnion($1.change) }
            scheduleRouteMaintenance(changes, migrations: Set(missing.map(\.key)))
        }
    }

    private static let noCoverageReason = "再生中の位置情報がありません"
    /// 「位置情報がありません」の曲を起動のたびに処理し直す期間
    private static let noCoverageRetryWindow: TimeInterval = 7 * 24 * 3600
    /// 前回、位置情報がなかった曲を処理し直した時刻（これより前に記録した曲は、もう処理し直さない）
    private static let noCoverageRetriedKey = "noCoverageRetriedThrough"
    private static let flightReason = "飛行機での移動は記録しません"
    /// これより速い平均の速さ（m/s）は飛行機とみなす
    private nonisolated static let flightSpeed: Double = 100

    private func markFailed(_ play: TrackPlayRecord, _ reason: String) {
        play.status = .failed
        play.failureReason = reason
        play.processedAt = Date()
        save()
    }

    private func fetchPlay(_ playID: UUID, in context: ModelContext? = nil) -> TrackPlayRecord? {
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.playID == playID })
        descriptor.fetchLimit = 1
        return try? (context ?? self.context).fetch(descriptor).first
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try RecordChanges.shared.savePlaybackChanges(in: context)
            return true
        } catch {
            return false
        }
    }
}
