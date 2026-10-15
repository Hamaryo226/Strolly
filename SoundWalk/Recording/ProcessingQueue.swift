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
    private let legRouter: any LegRouter
    private var waiting: [UUID: Waiting] = [:]
    private var latestLocationAt: [UUID: Date] = [:]
    private var roadQueue: [UUID] = []
    private var roadWorker: Task<Void, Never>?

    private struct Waiting {
        let sessionID: UUID
        let endedAt: Date
        let timeout: Task<Void, Never>
    }

    init(context: ModelContext, slicer: RouteSlicer = RouteSlicer(),
         roadMatcher: RoadMatcher = RoadMatcher(), legRouter: any LegRouter = MapKitLegRouter()) {
        self.context = context
        self.slicer = slicer
        self.roadMatcher = roadMatcher
        self.legRouter = legRouter
    }

    /// 完走が確定した再生を登録する
    func enqueue(playID: UUID) {
        guard let play = fetchPlay(playID), play.status == .pending,
              let endedAt = play.endedAt, let sessionID = play.session?.id else { return }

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
        let playing = TrackPlayStatus.playing.rawValue
        let pending = TrackPlayStatus.pending.rawValue
        let leftovers = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == playing || $0.statusRaw == pending }))) ?? []
        for play in leftovers {
            if play.status == .playing {
                play.status = .discarded
                play.discardReason = .recordingStopped
            } else {
                process(play.playID)
            }
        }
        save()
        enqueueUnmatchedRoutes()
    }

    // MARK: - 処理本体

    func process(_ playID: UUID) {
        waiting.removeValue(forKey: playID)?.timeout.cancel()
        guard let play = fetchPlay(playID), play.status == .pending else { return }
        guard let sessionID = play.session?.id, let startedAt = play.startedAt, let endedAt = play.endedAt else {
            markFailed(play, "再生情報が不完全です")
            return
        }

        let from = startedAt.addingTimeInterval(-slicer.maxEdgeGap)
        let to = endedAt.addingTimeInterval(slicer.maxEdgeGap)
        let descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.sessionID == sessionID && $0.timestamp >= from && $0.timestamp <= to },
            sortBy: [SortDescriptor(\.timestamp)])

        do {
            let samples = try context.fetch(descriptor).map(\.timedCoordinate)
            play.route = try slicer.slice(runs: play.runs, locations: samples)
            play.status = .processed
            play.processedAt = Date()
            play.failureReason = nil
            play.rawRoute = nil
            play.roadMatch = nil
            play.roadMatchedAt = nil
            save()
            enqueueRoadMatch(playID)
        } catch RouteSliceError.noLocationCoverage {
            markFailed(play, "再生中の位置情報がありません")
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
            play.roadMatchedAt = Date()  // マップの再描画のきっかけにする
        }
        save()
    }

    private func enqueueUnmatchedRoutes() {
        guard RoadMatchingSettings.isEnabled else { return }
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.roadMatchRaw == nil },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]))) ?? []
        plays.forEach { enqueueRoadMatch($0.playID) }
    }

    private func drainRoadQueue() async {
        while !roadQueue.isEmpty {
            let playID = roadQueue.removeFirst()
            guard RoadMatchingSettings.isEnabled,
                  let play = fetchPlay(playID), play.status == .processed,
                  let source = play.rawRoute ?? play.route else { continue }

            let result = await roadMatcher.match(source, using: legRouter)

            // 待っている間に設定や状態が変わっていないか確かめてから書き込む
            guard RoadMatchingSettings.isEnabled,
                  let play = fetchPlay(playID), play.status == .processed else { continue }
            if play.rawRouteData == nil { play.rawRoute = source }
            if result.matchedLegs > 0 { play.route = result.route }
            play.roadMatch = result.totalLegs == 0 ? .skipped
                : result.isFullyMatched ? .matched
                : result.matchedLegs > 0 ? .partial : .unmatched
            play.roadMatchedAt = Date()
            save()
        }
        roadWorker = nil
    }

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
