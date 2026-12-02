import Foundation

/// 判定の許容差。ポーリング間隔12秒・通信の揺らぎを前提にした初期値。
/// 観測の途切れ（電波が切れた・取得の失敗が続いた）は60秒まで許す（裏の12秒間隔で4回続けて失敗しても判定できる）
public struct TrackerConfig: Sendable, Equatable {
    /// 通信遅延などによる再生位置のズレの許容幅（秒）
    public var jitterTolerance: TimeInterval
    /// 音楽アプリのクロスフェード設定（秒）。この分だけ早く次の曲に移っても完走扱いにする
    public var crossfade: TimeInterval
    /// これより長く観測が途切れ、その間に一時停止があった疑いがある場合は検証不能として破棄する（秒）
    public var maxUnverifiedGap: TimeInterval
    /// これ以内の小さなシーク（前へも後ろへも、秒）は記録から外さない。
    /// 聴き逃した・聴き直した数秒は、その前後の再生ランをつないで扱う
    public var smallSeekTolerance: TimeInterval

    public init(jitterTolerance: TimeInterval = 2.0,
                crossfade: TimeInterval = 0,
                maxUnverifiedGap: TimeInterval = 60,
                smallSeekTolerance: TimeInterval = 5) {
        self.jitterTolerance = jitterTolerance
        self.crossfade = crossfade
        self.maxUnverifiedGap = maxUnverifiedGap
        self.smallSeekTolerance = smallSeekTolerance
    }
}

/// 再生スナップショット列から「0秒から最後までシーク・スキップなしで聴き切った再生」を検出する状態機械。
///
/// - 一時停止はOK（一時停止ごとに再生ランが分かれる）
/// - 数秒（`smallSeekTolerance`）以内の小さなシークはOK（そこで再生ランを分ける）
/// - それより大きなシーク・スキップ・頭出しは破棄
/// - 1曲リピートは完走ごとに別の再生として記録
/// - クロスフェードで早めに次の曲に移っても、次の曲が0秒付近から連続して始まっていれば完走
///
/// 不変条件: `.started(eligible: true)` を出した再生には、必ずちょうど1回 `.completed` か `.discarded` が続く。
public struct PlaybackTracker {
    public var config: TrackerConfig

    private var active: ActivePlay?
    /// 直前に何らかの観測をした時刻（記録開始時刻で初期化）。新しい曲が「観測より後に0秒から始まった」かの判定に使う
    private var lastObservedAt: Date
    private let makeID: @Sendable () -> UUID

    public init(recordingStartedAt: Date,
                config: TrackerConfig = .init(),
                makeID: @escaping @Sendable () -> UUID = { UUID() }) {
        self.config = config
        self.lastObservedAt = recordingStartedAt
        self.makeID = makeID
    }

    public var nowPlaying: NowPlaying? {
        guard let play = active else { return nil }
        return NowPlaying(playID: play.id, track: play.track,
                          isPlaying: play.last.isPlaying, isEligible: play.isEligible)
    }

    // MARK: - 入力

    public mutating func ingest(_ snapshot: PlaybackSnapshot) -> [TrackerEvent] {
        guard snapshot.observedAt >= lastObservedAt else { return [] }  // 順序が逆転したものは捨てる
        defer { lastObservedAt = snapshot.observedAt }

        var events: [TrackerEvent] = []
        guard let content = snapshot.content else {
            handleIdle(snapshot, events: &events)
            return events
        }
        if let play = active, content.identity == PlaybackContent.track(play.track).identity {
            advanceSameTrack(snapshot, events: &events)
        } else {
            if let play = active {
                close(play, handingOffTo: snapshot, sameTrack: false, events: &events)
                active = nil
            }
            if snapshot.track != nil {
                startCandidate(snapshot, events: &events)
            }
        }
        return events
    }

    /// 記録セッション終了時に呼ぶ。再生途中の曲は破棄（ちょうど鳴り終わっていれば完走）。
    public mutating func finish(at date: Date) -> [TrackerEvent] {
        var events: [TrackerEvent] = []
        defer { active = nil }
        guard var play = active, play.isEligible else { return events }
        let duration = play.track.durationMs
        switch play.phase {
        case .playing(let run):
            if run.songZero.addingTimeInterval(seconds(duration)) <= date.addingTimeInterval(config.jitterTolerance) {
                complete(&play, events: &events)
            } else {
                discard(&play, .recordingStopped, at: date, events: &events)
            }
        case .paused(let pausedMs):
            if pausedMs >= duration - crossfadeMs - toleranceMs {
                complete(&play, events: &events)
            } else {
                discard(&play, .recordingStopped, at: date, events: &events)
            }
        }
        return events
    }

    // MARK: - 状態遷移

    private mutating func startCandidate(_ s: PlaybackSnapshot, events: inout [TrackerEvent]) {
        guard let track = s.track else { return }
        let eligible: Bool
        let phase: Phase
        if s.isPlaying {
            // 0秒目の実時刻が、直前の観測（＝その時点ではこの曲は始まっていなかった）より後か
            eligible = s.songZero >= lastObservedAt.addingTimeInterval(-config.jitterTolerance - s.uncertainty)
            phase = .playing(OpenRun(songStartMs: 0, songZero: s.songZero))
        } else {
            eligible = s.progressMs <= tolerance(s)
            phase = .paused(atMs: 0)
        }
        let play = ActivePlay(id: makeID(), track: track, isEligible: eligible, phase: phase, last: s)
        active = play
        events.append(.started(playID: play.id, track: track, eligible: eligible, at: s.observedAt))
    }

    private mutating func advanceSameTrack(_ s: PlaybackSnapshot, events: inout [TrackerEvent]) {
        guard var play = active else { return }
        if play.track.artworkURL == nil { play.track.artworkURL = s.track?.artworkURL }
        let prev = play.last
        let dt = s.observedAt.timeIntervalSince(prev.observedAt)
        // 応答が遅かった観測は時刻がずれている恐れがあるので、その分だけ許容差を広げる
        let tol = tolerance(s, prev)
        let duration = play.track.durationMs

        // 0秒付近に戻った＝リピートで2周目に入った or 頭出し。前の再生を閉じて新しい再生を始める
        if s.progressMs + tol < prev.progressMs && isFreshStart(s, after: prev.observedAt) {
            close(play, handingOffTo: s, sameTrack: true, events: &events)
            active = nil
            startCandidate(s, events: &events)
            return
        }

        if play.isEligible {
            switch play.phase {
            case .playing(var run):
                let expected = Int((s.observedAt.timeIntervalSince(run.songZero) * 1000).rounded())
                // 観測の合間にシークした位置で区切る（直前に観測した位置）
                let split = min(max(prev.progressMs, run.songStartMs), duration)
                if s.progressMs > expected + tol {
                    if s.progressMs <= expected + tol + smallSeekMs {
                        // 数秒先へ飛ばしただけ。区切ってそのまま続ける
                        play.splitRun(run, atSongMs: split, resumingWith: s)
                    } else {
                        discard(&play, .seekedForward, at: s.observedAt, events: &events)
                    }
                } else if s.progressMs + tol < prev.progressMs {
                    if prev.progressMs - s.progressMs <= tol + smallSeekMs {
                        // 数秒戻して聴き直しただけ
                        play.splitRun(run, atSongMs: split, resumingWith: s)
                    } else {
                        discard(&play, .seekedBackward, at: s.observedAt, events: &events)
                    }
                } else if s.isPlaying {
                    let lag = expected - s.progressMs
                    if lag > tol {
                        // 観測の合間に一時停止→再開があった。直前の観測位置で再生ランを区切る
                        if dt > config.maxUnverifiedGap && !play.sawIdleSinceLast {
                            discard(&play, .unverifiableGap, at: s.observedAt, events: &events)
                        } else {
                            let split = min(max(prev.progressMs, run.songStartMs), duration)
                            play.append(run.closed(atSongMs: split))
                            play.phase = .playing(OpenRun(songStartMs: split, songZero: s.songZero))
                        }
                    } else {
                        run.addSample(songZero: s.songZero)
                        play.phase = .playing(run)
                    }
                } else {
                    let pausedAt = min(max(s.progressMs, run.songStartMs), duration)
                    play.append(run.closed(atSongMs: pausedAt))
                    play.phase = .paused(atMs: pausedAt)
                    if pausedAt >= duration - crossfadeMs - tol {
                        // 最後まで鳴って止まった（プレイリスト終端など）
                        complete(&play, events: &events)
                    }
                }

            case .paused(let pausedMs):
                // 一時停止中の数秒のシークは許す（再開したところから、止めた位置の続きとして扱う）
                let resume = OpenRun(songStartMs: pausedMs, songZero: s.songZero, notBefore: play.runs.last?.wallEnd)
                if !s.isPlaying {
                    if abs(s.progressMs - pausedMs) > tol + smallSeekMs {
                        discard(&play, s.progressMs > pausedMs ? .seekedForward : .seekedBackward,
                                at: s.observedAt, events: &events)
                    }
                } else if s.progressMs + tol + smallSeekMs < pausedMs {
                    discard(&play, .seekedBackward, at: s.observedAt, events: &events)
                } else if s.progressMs > pausedMs + Int(dt * 1000) + tol + smallSeekMs {
                    discard(&play, .seekedForward, at: s.observedAt, events: &events)
                } else {
                    play.phase = .playing(resume)
                }
            }
        }
        play.last = s
        play.sawIdleSinceLast = false
        active = play
    }

    /// 何も再生されていない（204）を観測した
    private mutating func handleIdle(_ s: PlaybackSnapshot, events: inout [TrackerEvent]) {
        guard var play = active, play.isEligible else { return }
        if case .playing(let run) = play.phase {
            let projectedEnd = run.songZero.addingTimeInterval(seconds(play.track.durationMs))
            if projectedEnd <= s.observedAt.addingTimeInterval(config.jitterTolerance) {
                // 鳴り終わってから再生が止まった
                if s.observedAt.timeIntervalSince(play.last.observedAt) <= config.maxUnverifiedGap {
                    complete(&play, events: &events)
                } else {
                    discard(&play, .unverifiableGap, at: s.observedAt, events: &events)
                }
                active = nil
                return
            }
        }
        play.sawIdleSinceLast = true
        active = play
    }

    /// 別の曲（またはリピートの2周目）に移ったときに、前の再生が完走だったかを判定する
    private func close(_ play: ActivePlay, handingOffTo s: PlaybackSnapshot,
                                sameTrack: Bool, events: inout [TrackerEvent]) {
        guard play.isEligible else { return }
        var play = play
        let skipReason: DiscardReason = sameTrack ? .restarted : .skipped
        let duration = play.track.durationMs
        let dt = s.observedAt.timeIntervalSince(play.last.observedAt)
        let jitter = config.jitterTolerance + max(s.uncertainty, play.last.uncertainty)

        switch play.phase {
        case .playing(let run):
            let projectedEnd = run.songZero.addingTimeInterval(seconds(duration))
            if s.isPlaying {
                let switchAt = s.songZero  // 次のものが0秒目だった時刻
                if switchAt < projectedEnd.addingTimeInterval(-config.crossfade - jitter) {
                    discard(&play, skipReason, at: s.observedAt, events: &events)
                } else if switchAt > projectedEnd.addingTimeInterval(jitter)
                            && (dt > config.maxUnverifiedGap || play.sawIdleSinceLast) {
                    discard(&play, .unverifiableGap, at: s.observedAt, events: &events)
                } else {
                    complete(&play, events: &events)
                }
            } else {
                if projectedEnd > s.observedAt.addingTimeInterval(jitter) {
                    discard(&play, skipReason, at: s.observedAt, events: &events)
                } else if dt > config.maxUnverifiedGap || play.sawIdleSinceLast {
                    discard(&play, .unverifiableGap, at: s.observedAt, events: &events)
                } else {
                    complete(&play, events: &events)
                }
            }
        case .paused(let pausedMs):
            if pausedMs >= duration - crossfadeMs - tolerance(s, play.last) {
                complete(&play, events: &events)
            } else {
                discard(&play, skipReason, at: s.observedAt, events: &events)
            }
        }
    }

    private func isFreshStart(_ s: PlaybackSnapshot, after date: Date) -> Bool {
        if s.isPlaying {
            return s.songZero >= date.addingTimeInterval(-config.jitterTolerance - s.uncertainty)
        }
        return s.progressMs <= tolerance(s)
    }

    private func complete(_ play: inout ActivePlay, events: inout [TrackerEvent]) {
        guard play.isEligible else { return }
        play.isEligible = false
        let duration = play.track.durationMs
        var runs = play.runs
        switch play.phase {
        case .playing(let run):
            let last = run.closed(atSongMs: duration)
            if last.songEndMs > last.songStartMs { runs.append(last) }
        case .paused:
            // 終端直前（クロスフェード分）で止まった場合は最後のランを曲の終わりまで延長
            if let last = runs.last, last.songEndMs < duration {
                runs[runs.count - 1] = PlayRun(
                    songStartMs: last.songStartMs, songEndMs: duration, wallStart: last.wallStart,
                    wallEnd: last.wallEnd.addingTimeInterval(seconds(duration - last.songEndMs)))
            }
        }
        guard let first = runs.first, first.songStartMs == 0, runs.last?.songEndMs == duration,
              zip(runs, runs.dropFirst()).allSatisfy({ $0.songEndMs == $1.songStartMs }) else {
            events.append(.discarded(playID: play.id, track: play.track, reason: .inconsistent,
                                     at: play.last.observedAt))
            return
        }
        events.append(.completed(CompletedPlay(playID: play.id, track: play.track, runs: runs)))
    }

    private func discard(_ play: inout ActivePlay, _ reason: DiscardReason, at date: Date,
                         events: inout [TrackerEvent]) {
        guard play.isEligible else { return }
        play.isEligible = false
        events.append(.discarded(playID: play.id, track: play.track, reason: reason, at: date))
    }

    // MARK: - helpers

    private var toleranceMs: Int { Int((config.jitterTolerance * 1000).rounded()) }
    /// 観測の時刻の不確かさを足した許容差（ミリ秒）
    private func tolerance(_ snapshots: PlaybackSnapshot...) -> Int {
        let extra = snapshots.map(\.uncertainty).max() ?? 0
        return toleranceMs + Int((extra * 1000).rounded())
    }
    private var crossfadeMs: Int { Int((config.crossfade * 1000).rounded()) }
    private var smallSeekMs: Int { Int((config.smallSeekTolerance * 1000).rounded()) }
    private func seconds(_ ms: Int) -> TimeInterval { Double(ms) / 1000 }
}

// MARK: - 内部状態

private struct ActivePlay {
    let id: UUID
    var track: TrackInfo
    /// まだ記録対象か。完走・破棄が確定したらfalse（以後イベントは出さないが、同じ曲の継続は追跡する）
    var isEligible: Bool
    var phase: Phase
    /// この再生について最後に得たスナップショット
    var last: PlaybackSnapshot
    var runs: [PlayRun] = []
    /// 最後のスナップショット以降に「何も再生されていない」を観測したか
    var sawIdleSinceLast = false

    init(id: UUID, track: TrackInfo, isEligible: Bool, phase: Phase, last: PlaybackSnapshot) {
        self.id = id
        self.track = track
        self.isEligible = isEligible
        self.phase = phase
        self.last = last
    }

    mutating func append(_ run: PlayRun) {
        if run.songEndMs > run.songStartMs { runs.append(run) }
    }

    /// 小さなシークのところで再生ランを区切り、シーク後の位置から続ける。
    /// 曲内の位置は区切った所からつなぎ（聴き逃した・聴き直した数秒は前後のランに含める）、
    /// 実時刻は前のランの終わりより前に戻らないようにする
    mutating func splitRun(_ run: OpenRun, atSongMs split: Int, resumingWith s: PlaybackSnapshot) {
        let closed = run.closed(atSongMs: split)
        append(closed)
        // シークしてすぐ一時停止したなら、区切った所で止まっているものとして続ける
        phase = s.isPlaying ? .playing(OpenRun(songStartMs: split, songZero: s.songZero, notBefore: closed.wallEnd))
                            : .paused(atMs: split)
    }
}

private enum Phase {
    case playing(OpenRun)
    case paused(atMs: Int)
}

/// 再生中のラン。曲内位置pの実時刻 = songZero + p
private struct OpenRun {
    let songStartMs: Int
    private var zeroSum: TimeInterval
    private var sampleCount: Int

    /// このランが始まった実時刻の下限（小さなシークで前へ飛ばしたとき、前のランと実時刻が重ならないように）
    private let notBefore: Date?

    init(songStartMs: Int, songZero: Date, notBefore: Date? = nil) {
        self.songStartMs = songStartMs
        self.zeroSum = songZero.timeIntervalSinceReferenceDate
        self.sampleCount = 1
        self.notBefore = notBefore
    }

    /// 複数回の観測の平均で0秒目の実時刻を推定（通信遅延のばらつきを均す）
    var songZero: Date { Date(timeIntervalSinceReferenceDate: zeroSum / Double(sampleCount)) }

    mutating func addSample(songZero: Date) {
        zeroSum += songZero.timeIntervalSinceReferenceDate
        sampleCount += 1
    }

    func closed(atSongMs end: Int) -> PlayRun {
        let start = songZero.addingTimeInterval(Double(songStartMs) / 1000)
        let wallStart = notBefore.map { max(start, $0) } ?? start
        return PlayRun(songStartMs: songStartMs, songEndMs: end,
                       wallStart: wallStart,
                       wallEnd: max(wallStart, songZero.addingTimeInterval(Double(end) / 1000)))
    }
}
