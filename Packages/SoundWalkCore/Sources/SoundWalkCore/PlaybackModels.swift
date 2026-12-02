import Foundation

// MARK: - 再生ソースから流れてくる共通形式

/// 楽曲のメタデータ。Apple Music の曲をこの形に変換する。
public struct TrackInfo: Sendable, Hashable, Codable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    public var durationMs: Int
    public var artworkURL: URL?
    public var source: MusicSourceKind

    public init(id: String, title: String, artist: String, album: String? = nil,
                durationMs: Int, artworkURL: URL? = nil, source: MusicSourceKind = .appleMusic) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.artworkURL = artworkURL
        self.source = source
    }
}

public enum MusicSourceKind: String, Sendable, Codable {
    case appleMusic
}

/// 再生中のもの。楽曲以外（ポッドキャスト等）は `.other` にして「曲の切り替わり」として扱う。
public enum PlaybackContent: Sendable, Equatable {
    case track(TrackInfo)
    case other(id: String?)

    var identity: String {
        switch self {
        case .track(let t): return "track:\(t.source.rawValue):\(t.id)"
        case .other(let id): return "other:\(id ?? "-")"
        }
    }
}

/// ある時点の再生状態。`content == nil` は何も再生されていない状態。
public struct PlaybackSnapshot: Sendable, Equatable {
    /// 端末側で状態を取得した時刻（リクエスト送信と受信の中間を推奨）
    public var observedAt: Date
    public var content: PlaybackContent?
    public var progressMs: Int
    public var isPlaying: Bool
    /// `observedAt` の不確かさ（秒）。応答に時間がかかるほど、実際に状態を取った時刻がずれている恐れが大きい
    /// （通信の往復時間の半分）。電波が弱いときに、このずれをシークと見間違えないよう許容差に足す
    public var uncertainty: TimeInterval

    public init(observedAt: Date, content: PlaybackContent?, progressMs: Int = 0, isPlaying: Bool = false,
                uncertainty: TimeInterval = 0) {
        self.observedAt = observedAt
        self.content = content
        self.progressMs = progressMs
        self.isPlaying = isPlaying
        self.uncertainty = uncertainty
    }

    public var track: TrackInfo? {
        if case .track(let t) = content { return t }
        return nil
    }

    /// 再生中なら「曲の0秒目が鳴っていた実時刻」の推定値
    var songZero: Date {
        observedAt.addingTimeInterval(-Double(progressMs) / 1000)
    }
}

/// 再生情報の供給元。記録側が決めた時刻に現在の状態を読む。
public protocol MusicSource: Sendable {
    var interval: TimeInterval { get }
    @MainActor func snapshot() -> PlaybackSnapshot
}

// MARK: - 判定結果

/// 一時停止なしで連続して鳴っていた区間。曲内位置と実時刻が1対1に対応する。
public struct PlayRun: Sendable, Equatable, Codable {
    public var songStartMs: Int
    public var songEndMs: Int
    public var wallStart: Date
    public var wallEnd: Date

    public init(songStartMs: Int, songEndMs: Int, wallStart: Date, wallEnd: Date) {
        self.songStartMs = songStartMs
        self.songEndMs = songEndMs
        self.wallStart = wallStart
        self.wallEnd = wallEnd
    }
}

/// 0秒から最後までシーク・スキップなしで聴き切った1回の再生。
/// `runs` は曲内位置が途切れずにつながっている（runs[i].songEndMs == runs[i+1].songStartMs）。
public struct CompletedPlay: Sendable, Equatable {
    public let playID: UUID
    public let track: TrackInfo
    public let runs: [PlayRun]

    public var startedAt: Date { runs.first!.wallStart }
    public var endedAt: Date { runs.last!.wallEnd }

    /// 曲内位置 → 実時刻。シークバー操作をマップ上の位置に変換するときに使う。
    public func wallTime(atSongMs ms: Int) -> Date {
        let ms = min(max(ms, 0), track.durationMs)
        let run = runs.first { ms <= $0.songEndMs } ?? runs.last!
        return run.wallStart.addingTimeInterval(Double(ms - run.songStartMs) / 1000)
    }
}

public enum DiscardReason: String, Sendable, Codable {
    case seekedForward
    case seekedBackward
    case skipped
    case restarted
    case unverifiableGap
    case recordingStopped
    case inconsistent
}

public enum TrackerEvent: Sendable, Equatable {
    /// 新しい再生を観測した。`eligible == false`（途中から始まっていた等）なら以降のイベントは来ない。
    case started(playID: UUID, track: TrackInfo, eligible: Bool, at: Date)
    case completed(CompletedPlay)
    case discarded(playID: UUID, track: TrackInfo, reason: DiscardReason, at: Date)
}

/// 「再生中」バナー用の現在状態
public struct NowPlaying: Sendable, Equatable {
    public var playID: UUID
    public var track: TrackInfo
    public var isPlaying: Bool
    /// まだ記録対象の可能性があるか（シーク等で外れたらfalse）
    public var isEligible: Bool

    public init(playID: UUID, track: TrackInfo, isPlaying: Bool, isEligible: Bool) {
        self.playID = playID
        self.track = track
        self.isPlaying = isPlaying
        self.isEligible = isEligible
    }
}
