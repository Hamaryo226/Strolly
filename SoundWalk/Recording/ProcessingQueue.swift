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
    private var roadQueue: [UUID] = []
    private var roadWorker: Task<Void, Never>?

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
        guard !play.isEstimated, !play.isRecovered, let sessionID = play.session?.id else {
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
        ready.forEach(process)
    }

    /// 記録終了時に呼ぶ。待機中のものを即処理する
    func flush(sessionID: UUID) {
        let targets = waiting.filter { $0.value.sessionID == sessionID }.map(\.key)
        targets.forEach(process)
        latestLocationAt[sessionID] = nil
    }

    /// 起動時に呼ぶ。強制終了などで取り残された再生を片付ける
    func recoverLeftovers() {
        closeInterruptedSessions()
        rematchSparseRoutesOnce()
        let playing = TrackPlayStatus.playing.rawValue
        let pending = TrackPlayStatus.pending.rawValue
        // 立ち止まったまま聴いて「位置情報がありません」になっていたものも、もう一度処理する。
        // 起動のたびに全部を処理し直すと、そうした曲がたまったとき（数千曲）に起動が何秒も止まるので、最近（7日以内）の曲だけ
        // 処理し直すのは、前回の起動で処理し直したあとに記録した曲だけ（1曲につき1回）。
        // 毎回処理し直すと、位置情報が届かなかった曲がたまったとき（数千曲）に、起動のたびに画面が長く止まる
        // （別のアプリから戻ったときに iOS がアプリを終了していると、その間プレイヤーなどの画面が固まって見えた）
        let failed = TrackPlayStatus.failed.rawValue
        let noCoverage = Self.noCoverageReason
        let retriedThrough = UserDefaults.standard.object(forKey: Self.noCoverageRetriedKey) as? Date ?? .distantPast
        let retrySince = max(Date().addingTimeInterval(-Self.noCoverageRetryWindow), retriedThrough)
        let leftovers = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == playing || $0.statusRaw == pending
                || ($0.statusRaw == failed && $0.failureReason == noCoverage && !$0.isEstimated
                    && $0.observedAt >= retrySince) }))) ?? []
        var retries: [UUID] = []
        for play in leftovers {
            if play.status == .playing {
                play.status = .discarded
                play.discardReason = .recordingStopped
            } else {
                if play.status == .failed { play.status = .pending }
                retries.append(play.playID)
            }
        }
        // 先に保存してから1曲ずつ読む（保存していない変更があると、曲を読むたびに変更のある曲を全部調べて遅い）
        save()
        UserDefaults.standard.set(Date(), forKey: Self.noCoverageRetriedKey)
        // 1曲ずつ順に処理し、曲の間で画面の描き直しに譲る（全部を一度に始めると、終わるまで操作を受け付けない）
        Task { [weak self] in
            for playID in retries {
                guard let self else { return }
                await self.processNow(playID)
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        attachMotionToRecentPlaysOnce()
        recheckRailsOnce()
        rematchBoundariesOnce()
        rematchStillnessOnce()
        recheckStationRidesOnce()
        recheckRailGapsOnce()
        enqueueUnmatchedRoutes()
    }

    /// 歩数・動きの種類を使うようになる前に処理した、iPhone に記録が残っている（7日以内の）ルートを、
    /// 一度だけ補正し直す（許可がなければ、許可されたあとに起動したときに行う）
    private func attachMotionToRecentPlaysOnce() {
        let key = "motionRematchDone"
        guard MotionHistory.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        rematchRecentPlaysWithMotion()
        UserDefaults.standard.set(true, forKey: key)
    }

    private func rematchRecentPlaysWithMotion() {
        let processed = TrackPlayStatus.processed.rawValue
        let since = Date().addingTimeInterval(-MotionHistory.retention + 3600)
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.motionData == nil && $0.roadMatchRaw != nil }))) ?? []
        for play in plays where (play.endedAt ?? .distantPast) > since {
            play.roadMatch = nil
        }
        save()
    }

    /// 歩数・動きの種類を補正に使うかの切り替え。使ったルート・使えるルートを補正し直す
    func setMotionMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: MotionSettings.key)
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.motionData != nil && $0.roadMatchRaw != nil }))) ?? []
        plays.forEach { $0.roadMatch = nil }
        save()
        if enabled { rematchRecentPlaysWithMotion() }
        enqueueUnmatchedRoutes()
    }

    /// 動きと運動の許可が出たとき
    func motionAuthorizationChanged() {
        attachMotionToRecentPlaysOnce()
        enqueueUnmatchedRoutes()
    }

    /// 点がまばらで直線になっていたルートを、時間から道を選ぶ補正で一度だけやり直す
    /// （この補正より前に処理したルート。道沿い補正の待ちに入れ直す）
    private func rematchSparseRoutesOnce() {
        let key = "sparseRouteRematchDone"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.roadMatchRaw != nil }))) ?? []
        for play in plays {
            guard let raw = play.rawRoute ?? play.route else { continue }
            let sparse = raw.segments.contains { segment in
                zip(segment.points, segment.points.dropFirst())
                    .contains { $0.coordinate.distance(to: $1.coordinate) > RoadMatchConfig().sparseSpacing }
            }
            if sparse {
                if play.rawRouteData == nil { play.rawRoute = raw }
                play.roadMatch = nil
            }
        }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 処理落ち・iOSによる終了で閉じられなかった記録の回を、最後に位置を取った時刻で閉じる
    /// （起動時、新しい回を始める前に呼ぶ）
    private func closeInterruptedSessions() {
        let open = (try? context.fetch(FetchDescriptor<RecordingSession>(
            predicate: #Predicate { $0.endedAt == nil }))) ?? []
        for session in open {
            let id = session.id
            var last = FetchDescriptor<LocationSample>(
                predicate: #Predicate { $0.sessionID == id },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            last.fetchLimit = 1
            session.endedAt = (try? context.fetch(last).first?.timestamp) ?? session.startedAt
        }
    }

    // MARK: - 処理本体

    /// アプリが終了していた・あとから確かめた再生で、その場にいたかを確かめるために遡る長さ
    private static let stillLookback: TimeInterval = 30 * 60

    func process(_ playID: UUID) {
        Task { [weak self] in await self?.processNow(playID) }
    }

    /// 1曲を処理し終えるまで待つ（起動時の処理し直しで、1曲ずつ順に進めるため）
    private func processNow(_ playID: UUID) async {
        waiting.removeValue(forKey: playID)?.timeout.cancel()
        guard !processing.contains(playID),
              let play = fetchPlay(playID), play.status == .pending else { return }
        // 先にその時間帯の歩数と動きの種類を読む（iPhone に記録が残っていれば。読めなければ nil）
        let past = play.isEstimated || play.isRecovered || play.session == nil
        let window = play.startedAt.flatMap { start in
            play.endedAt.map { (past ? start.addingTimeInterval(-Self.stillLookback) : start, $0) }
        }
        processing.insert(playID)
        let motion = if let window { await motionHistory.timeline(from: window.0, to: window.1) } else { MotionTimeline?.none }
        processing.remove(playID)
        process(playID, motion: motion)
    }

    private func process(_ playID: UUID, motion: MotionTimeline?) {
        guard let play = fetchPlay(playID), play.status == .pending else { return }
        guard let startedAt = play.startedAt, let endedAt = play.endedAt,
              play.isEstimated || play.session != nil else {
            markFailed(play, "再生情報が不完全です")
            return
        }

        let from = startedAt.addingTimeInterval(-slicer.maxEdgeGap)
        let to = endedAt.addingTimeInterval(slicer.maxEdgeGap)
        let descriptor: FetchDescriptor<LocationSample>
        // 同じセッション＝その間ずっと位置を記録していた。サンプルがなければ動いていない
        var held: [LocationSample] = []
        if let sessionID = play.session?.id, !play.isEstimated, !play.isRecovered {
            // 立ち止まったまま聴いた曲のために、区間より前の最後のサンプルも使う
            var before = FetchDescriptor<LocationSample>(
                predicate: #Predicate { $0.sessionID == sessionID && $0.timestamp < from },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            before.fetchLimit = 1
            held = (try? context.fetch(before)) ?? []
            descriptor = FetchDescriptor(
                predicate: #Predicate { $0.sessionID == sessionID && $0.timestamp >= from && $0.timestamp <= to },
                sortBy: [SortDescriptor(\.timestamp)])
        } else {
            // 補完した再生はどのセッションにも属さないので、時刻だけで探す
            descriptor = FetchDescriptor(
                predicate: #Predicate { $0.timestamp >= from && $0.timestamp <= to },
                sortBy: [SortDescriptor(\.timestamp)])
        }

        do {
            var samples = try (held + context.fetch(descriptor)).map(\.timedCoordinate)
            var holds = !play.isEstimated && !play.isRecovered && play.session != nil
            // アプリが終了していた間の再生でも、歩数がなく止まっていたと分かれば、最後に分かっていた地点で
            // 聴いていたとみなせる（その地点から曲の終わりまで、ずっと歩いていなかったときだけ）
            if !holds, let motion, samples.allSatisfy({ $0.timestamp > startedAt }) {
                let lookback = startedAt.addingTimeInterval(-Self.stillLookback)
                var last = FetchDescriptor<LocationSample>(
                    predicate: #Predicate { $0.timestamp < startedAt && $0.timestamp >= lookback },
                    sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
                last.fetchLimit = 1
                if let anchor = try context.fetch(last).first?.timedCoordinate,
                   motion.isStill(from: anchor.timestamp, to: endedAt) {
                    if !samples.contains(anchor) { samples.insert(anchor, at: 0) }
                    holds = true
                }
            }
            let route = try slicer.slice(runs: play.runs, locations: samples, holdsPosition: holds)
            // 飛行機の移動（平均で時速360km超。新幹線より速い）は記録しない
            let seconds = route.segments.reduce(0) { $0 + $1.wallEnd.timeIntervalSince($1.wallStart) }
            if seconds > 0, route.distanceMeters / seconds > Self.flightSpeed {
                markFailed(play, Self.flightReason)
                return
            }
            play.route = route
            play.motion = motion
            play.status = .processed
            play.processedAt = Date()
            play.failureReason = nil
            play.rawRoute = nil
            play.roadMatch = nil
            play.roadMatchedAt = nil
            play.railStretchCount = 0
            play.railChecked = false
            save()
            RecordChanges.shared.changed()
            // ウィジェットの今日の曲数・距離
            WidgetBridge.refreshCounts(context: context)
            SpotlightIndexer.reindex()
            enqueueRoadMatch(playID)
        } catch RouteSliceError.noLocationCoverage {
            markFailed(play, Self.noCoverageReason)
        } catch {
            markFailed(play, error.localizedDescription)
        }
    }

    // MARK: - 道沿い補正

    func enqueueRoadMatch(_ playID: UUID) {
        guard RoadMatchingSettings.isEnabled, !roadQueue.contains(playID) else { return }
        roadQueue.append(playID)
        if roadWorker == nil {
            roadWorker = Task { [weak self] in await self?.drainRoadQueue() }
        }
    }

    /// 設定の切り替え。オフにしたらGPSのままのルートに戻し、オンにしたら未補正のものを補正する
    func setRoadMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: RoadMatchingSettings.key)
        if enabled {
            enqueueUnmatchedRoutes()
            return
        }
        roadQueue.removeAll()
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.rawRouteData != nil }))) ?? []
        for play in plays {
            play.route = play.rawRoute
            play.rawRoute = nil
            play.roadMatch = nil
            play.railStretchCount = 0
            play.railChecked = false
            play.roadMatchedAt = Date()  // マップの再描画のきっかけにする
        }
        save()
    }

    /// 電車の区間を線路に合わせるかの切り替え。オンにしたら電車らしい区間のあるルートを見分け直し、
    /// オフにしたら線路に合わせたルートを道沿いの補正だけでやり直す
    func setRailMatching(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: RailMatchingSettings.key)
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed }))) ?? []
        for play in plays {
            if enabled {
                play.railChecked = false
            } else if play.railStretchCount > 0 {
                play.roadMatch = nil
                play.railStretchCount = 0
            }
        }
        save()
        enqueueUnmatchedRoutes()
    }

    private func enqueueUnmatchedRoutes() {
        guard RoadMatchingSettings.isEnabled else { return }
        let processed = TrackPlayStatus.processed.rawValue
        // 未補正のものと、電車の区間を見分ける前に補正したもの（見分け直す）
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && ($0.roadMatchRaw == nil || !$0.railChecked) },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]))) ?? []
        plays.forEach { enqueueRoadMatch($0.playID) }
    }

    private func drainRoadQueue() async {
        var railsUnavailable: [UUID] = []
        while !roadQueue.isEmpty {
            let playID = roadQueue.removeFirst()
            guard RoadMatchingSettings.isEnabled,
                  let queued = fetchPlay(playID), queued.status == .processed,
                  let source = queued.rawRoute ?? queued.route else { continue }

            // 歩数と動きの種類（処理したときに写したもの。前に処理した再生で記録が残っていれば、ここで読む）
            var motion: MotionTimeline?
            if MotionHistory.isEnabled {
                motion = queued.motion
                if motion == nil, let start = queued.startedAt, let end = queued.endedAt {
                    motion = await motionHistory.timeline(from: start, to: end)
                    if let motion, let stored = fetchPlay(playID) { stored.motion = motion }
                }
            }
            guard let play = fetchPlay(playID), play.status == .processed else { continue }
            let transitMatcher = transitMatcher.using(motion: motion)
            var roadMatcher = roadMatcher
            roadMatcher.motion = motion

            // 曲の前後の位置（前後の曲を聴いていた間も）。電車に乗っている間を、曲で区切らずに続けて見分ける
            // 道沿いの補正でも、曲の端を通った道を決めるのに使う
            let nearby = surroundingLocations(of: play)

            // 前に道沿い補正したルートで、電車らしい区間がなければ見分けたことにするだけ（補正し直さない）
            let usesRails = RailMatchingSettings.isEnabled && transitMatcher.hasCandidates(source, context: nearby)
            if play.roadMatch != nil && !usesRails {
                play.railChecked = true
                save()
                continue
            }

            // 電車に乗っていた区間は線路に、歩いた区間は道に沿わせる
            let result: TransitMatchResult
            // 間引き・射影・線路の最短の道のりなどの計算は重いので、画面の動きを止めないよう別の所で行う
            let (transit, roads, rails, router) = (transitMatcher, roadMatcher, railProvider, legRouter)
            if usesRails {
                result = await Task.detached(priority: .utility) {
                    await transit.match(source, rails: rails, using: router, context: nearby)
                }.value
            } else {
                result = await Task.detached(priority: .utility) {
                    let road = await roads.match(source, using: router, context: nearby)
                    return TransitMatchResult(route: road.route, matchedLegs: road.matchedLegs,
                                              totalLegs: road.totalLegs, railStretches: 0)
                }.value
            }

            // 待っている間に設定や状態が変わっていないか確かめてから書き込む
            guard RoadMatchingSettings.isEnabled,
                  let play = fetchPlay(playID), play.status == .processed else { continue }
            if play.rawRouteData == nil { play.rawRoute = source }
            // 道に合わせられなかった区間も、止まっていた間の揺れを抑えた形にはする（揺れたままの線を残さない）
            if result.matchedLegs > 0 || result.route != source { play.route = result.route }
            // 続けて聴いた前後の曲の、補正し終えた端と同じ所にする（曲の切れ目で道が途切れて見えないように）
            joinNeighbors(of: play)
            play.roadMatch = result.totalLegs == 0 ? .skipped
                : result.matchedLegs == result.totalLegs ? .matched
                : result.matchedLegs > 0 ? .partial : .unmatched
            play.railStretchCount = result.matchedLegs > 0 ? result.railStretches : 0
            // 線路を読めなかったときは、少し待って見分け直す（次に起動したときにも）
            play.railChecked = !result.railsUnavailable
            if result.railsUnavailable { railsUnavailable.append(playID) }
            play.roadMatchedAt = Date()
            save()
            RecordChanges.shared.changed()
        }
        roadWorker = nil
        if !railsUnavailable.isEmpty { retryRails(railsUnavailable) }
    }

    private var railRetryTask: Task<Void, Never>?
    /// 線路を読めなかった曲を見分け直すまでの間（公開のサーバーが混んでいた。続けて断られると、もっと待つ）
    private static let railRetryDelay: Duration = .seconds(5 * 60)

    /// 線路を読めなかった曲を、しばらく待ってから見分け直す（電車に乗っている間に混んでいても、その日のうちに直す）
    private func retryRails(_ playIDs: [UUID]) {
        guard railRetryTask == nil else { return }
        railRetryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.railRetryDelay)
            guard let self else { return }
            self.railRetryTask = nil
            let processed = TrackPlayStatus.processed.rawValue
            let waiting = (try? self.context.fetch(FetchDescriptor<TrackPlayRecord>(
                predicate: #Predicate { $0.statusRaw == processed && !$0.railChecked && $0.roadMatchRaw != nil }))) ?? []
            waiting.forEach { self.enqueueRoadMatch($0.playID) }
        }
    }

    /// 続けて聴いたとみなす、前の曲の終わりと次の曲の始まりの間（秒）
    private static let continuousGap: TimeInterval = 15
    /// 端を合わせてよい距離（m）。これより離れていれば、間に記録の切れ目があったとみなして合わせない
    private static let maxJoinShift: Double = 80

    /// 前の曲の終点・次の曲の始点（道沿い補正を終えたもの）に、この曲の始点・終点を合わせる。
    /// 後から補正した曲のほうが、先に補正し終えた隣の曲に合わせる
    private func joinNeighbors(of play: TrackPlayRecord) {
        guard var route = play.route, let start = play.startedAt, let end = play.endedAt else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let id = play.playID
        let from = start.addingTimeInterval(-3 * 3600), to = end.addingTimeInterval(3 * 3600)
        let nearby = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.roadMatchRaw != nil && $0.playID != id
                && $0.observedAt >= from && $0.observedAt <= to }))) ?? []
        let previous = nearby.filter { other in
            guard let otherEnd = other.endedAt else { return false }
            return otherEnd <= start.addingTimeInterval(1) && start.timeIntervalSince(otherEnd) <= Self.continuousGap
        }.max { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }
        let next = nearby.filter { other in
            guard let otherStart = other.startedAt else { return false }
            return otherStart >= end.addingTimeInterval(-1) && otherStart.timeIntervalSince(end) <= Self.continuousGap
        }.min { ($0.startedAt ?? .distantFuture) < ($1.startedAt ?? .distantFuture) }
        if let p = previous?.route?.segments.last?.points.last?.coordinate {
            route = route.withStart(at: p, maxShift: Self.maxJoinShift)
        }
        if let p = next?.route?.segments.first?.points.first?.coordinate {
            route = route.withEnd(at: p, maxShift: Self.maxJoinShift)
        }
        if route != play.route { play.route = route }
    }

    /// 曲の前後 `contextWindow` 以内に記録した位置（曲の間の分は含めない）
    private func surroundingLocations(of play: TrackPlayRecord) -> [TimedCoordinate] {
        guard let start = play.startedAt, let end = play.endedAt else { return [] }
        let window = transitMatcher.config.contextWindow
        let from = start.addingTimeInterval(-window), to = end.addingTimeInterval(window)
        let samples = (try? context.fetch(FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= from && $0.timestamp <= to },
            sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        return samples.filter { $0.timestamp < start || $0.timestamp > end }.map(\.timedCoordinate)
    }

    /// 曲の端を前後の位置も使って道に合わせ、続けて聴いた曲の端をそろえるようにしたので、最近（14日以内）の
    /// ルートを一度だけ補正し直す（経路検索は1秒に1回なので、すべての記録はやり直さない。新しい順に行う）
    private func rematchBoundariesOnce() {
        let key = "boundaryRematchDone"
        guard RoadMatchingSettings.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let since = Date().addingTimeInterval(-14 * 24 * 3600)
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.roadMatchRaw != nil && $0.observedAt >= since }))) ?? []
        for play in plays { play.roadMatch = nil }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 駅から駅への移動も電車の候補にした（`TransitMatcher.stationRideRanges`）ので、一度だけ見分け直す
    private func recheckStationRidesOnce() {
        let key = "railRecheckStationsDone"
        guard RailMatchingSettings.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.railChecked }))) ?? []
        for play in plays { play.railChecked = false }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 止まっていた間の GPS の揺れを抑えるようにした（`StillnessFilter`）ので、最近（14日）のルートを一度だけ補正し直す
    private func rematchStillnessOnce() {
        let key = "stillnessRematchDone"
        guard RoadMatchingSettings.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let since = Date().addingTimeInterval(-14 * 24 * 3600)
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.roadMatchRaw != nil && $0.observedAt >= since }))) ?? []
        for play in plays { play.roadMatch = nil }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 乗っている途中の駅での長い停車・徐行・GPS の乱れで、間だけが道沿いになっていたのを直した
    /// （`TransitMatcher.bridge` など）ので、一度だけ見分け直す
    private func recheckRailGapsOnce() {
        let key = "railRecheckGapsDone"
        guard RailMatchingSettings.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.railChecked }))) ?? []
        for play in plays { play.railChecked = false }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 電車の見分け方を変えた（前後の曲の位置も使う・GPS の揺れに強くした）ので、一度だけ見分け直す
    private func recheckRailsOnce() {
        let key = "railRecheckV2Done"
        guard RailMatchingSettings.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.railChecked }))) ?? []
        for play in plays { play.railChecked = false }
        save()
        UserDefaults.standard.set(true, forKey: key)
    }

    private static let noCoverageReason = "再生中の位置情報がありません"
    /// 「位置情報がありません」の曲を起動のたびに処理し直す期間
    private static let noCoverageRetryWindow: TimeInterval = 7 * 24 * 3600
    /// 前回、位置情報がなかった曲を処理し直した時刻（これより前に記録した曲は、もう処理し直さない）
    private static let noCoverageRetriedKey = "noCoverageRetriedThrough"
    private static let flightReason = "飛行機での移動は記録しません"
    /// これより速い平均の速さ（m/s）は飛行機とみなす
    private static let flightSpeed: Double = 100

    private func markFailed(_ play: TrackPlayRecord, _ reason: String) {
        play.status = .failed
        play.failureReason = reason
        play.processedAt = Date()
        save()
    }

    private func fetchPlay(_ playID: UUID) -> TrackPlayRecord? {
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.playID == playID })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func save() {
        try? context.save()
    }
}
