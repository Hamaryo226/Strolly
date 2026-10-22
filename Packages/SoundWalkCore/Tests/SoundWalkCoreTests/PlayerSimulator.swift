import Foundation
@testable import SoundWalkCore

/// テスト用の簡易プレイヤー。キュー・自然な曲送り・一時停止・シーク・スキップ・クロスフェードを再現し、
/// ポーリング間隔前後でスナップショットを取って PlaybackTracker に流す。
struct PlayerSimulator {
    enum Item {
        case track(TrackInfo)
        case other(String, seconds: TimeInterval)

        var duration: TimeInterval {
            switch self {
            case .track(let t): return Double(t.durationMs) / 1000
            case .other(_, let s): return s
            }
        }
    }

    enum Action {
        case pause, resume, skip
        case seek(to: TimeInterval)
    }

    var queue: [Item]
    var current: Item?
    var position: TimeInterval = 0
    var isPlaying: Bool
    var crossfade: TimeInterval
    var repeatOne: Bool
    var now: TimeInterval = 0

    init(queue: [Item], crossfade: TimeInterval = 0, repeatOne: Bool = false) {
        var q = queue
        current = q.isEmpty ? nil : q.removeFirst()
        self.queue = q
        isPlaying = current != nil
        self.crossfade = crossfade
        self.repeatOne = repeatOne
    }

    mutating func advance(to t: TimeInterval) {
        while now < t {
            guard isPlaying, let item = current else { now = t; return }
            let remaining = item.duration - crossfade - position
            let step = t - now
            if step < remaining {
                position += step
                now = t
            } else {
                now += max(remaining, 0)
                nextItem()
            }
        }
    }

    mutating func nextItem() {
        if repeatOne { position = 0; return }
        position = 0
        if queue.isEmpty {
            current = nil
            isPlaying = false
        } else {
            current = queue.removeFirst()
        }
    }

    mutating func apply(_ action: Action) {
        switch action {
        case .pause: isPlaying = false
        case .resume: isPlaying = true
        case .skip: nextItem()
        case .seek(let to): position = to
        }
    }

    func snapshot(base: Date, latency: TimeInterval) -> PlaybackSnapshot {
        let observedAt = base.addingTimeInterval(now + latency)
        switch current {
        case nil:
            return PlaybackSnapshot(observedAt: observedAt, content: nil)
        case .track(let t)?:
            return PlaybackSnapshot(observedAt: observedAt, content: .track(t),
                                    progressMs: Int(position * 1000), isPlaying: isPlaying)
        case .other(let id, _)?:
            return PlaybackSnapshot(observedAt: observedAt, content: .other(id: id),
                                    progressMs: Int(position * 1000), isPlaying: isPlaying)
        }
    }
}

/// 再現性のある擬似乱数（テストのばらつきを固定するため）
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// シミュレーションを回して Tracker のイベント列を返す
/// アプリが再生状態を残す間隔（RecordingCoordinator.snapshotStoreInterval）に合わせる
let pollInterval: TimeInterval = 12

func simulate(queue: [PlayerSimulator.Item],
              actions: [(TimeInterval, PlayerSimulator.Action)] = [],
              until end: TimeInterval,
              recordingStart: TimeInterval = 0,
              crossfade: TimeInterval = 0,
              repeatOne: Bool = false,
              gaps: [ClosedRange<TimeInterval>] = [],
              interval: TimeInterval = pollInterval,
              seed: UInt64 = 1) -> [TrackerEvent] {
    let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var rng = SeededRandom(seed: seed)
    var player = PlayerSimulator(queue: queue, crossfade: crossfade, repeatOne: repeatOne)
    var tracker = PlaybackTracker(recordingStartedAt: base.addingTimeInterval(recordingStart),
                                  config: TrackerConfig(crossfade: crossfade))
    let sorted = actions.sorted { $0.0 < $1.0 }
    var nextAction = 0
    var events: [TrackerEvent] = []
    var t = recordingStart + 0.5
    while t < end {
        while nextAction < sorted.count && sorted[nextAction].0 <= t {
            player.advance(to: sorted[nextAction].0)
            player.apply(sorted[nextAction].1)
            nextAction += 1
        }
        player.advance(to: t)
        if !gaps.contains(where: { $0.contains(t) }) {
            let latency = Double.random(in: 0...0.4, using: &rng)
            events += tracker.ingest(player.snapshot(base: base, latency: latency))
        }
        t += interval + Double.random(in: -0.3...0.3, using: &rng)
    }
    events += tracker.finish(at: base.addingTimeInterval(t))
    return events
}

/// テストで比較しやすい形（started は除く）
enum Outcome: Equatable, CustomStringConvertible {
    case completed(String)
    case discarded(String, DiscardReason)

    var description: String {
        switch self {
        case .completed(let id): return "completed(\(id))"
        case .discarded(let id, let r): return "discarded(\(id), \(r))"
        }
    }
}

func outcomes(_ events: [TrackerEvent]) -> [Outcome] {
    events.compactMap {
        switch $0 {
        case .started: return nil
        case .completed(let p): return .completed(p.track.id)
        case .discarded(_, let track, let reason, _): return .discarded(track.id, reason)
        }
    }
}
