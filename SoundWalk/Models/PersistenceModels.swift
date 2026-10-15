import Foundation
import SwiftData
import SoundWalkCore

/// 記録1回分（「記録開始」〜「記録終了」）
@Model
final class RecordingSession {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var endedAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \LocationSample.session)
    var locations: [LocationSample] = []

    @Relationship(deleteRule: .cascade, inverse: \PlaybackSnapshotRecord.session)
    var snapshots: [PlaybackSnapshotRecord] = []

    @Relationship(deleteRule: .cascade, inverse: \TrackPlayRecord.session)
    var plays: [TrackPlayRecord] = []

    init(id: UUID = UUID(), startedAt: Date) {
        self.id = id
        self.startedAt = startedAt
    }
}

@Model
final class LocationSample {
    /// 時間範囲での検索を速く・単純にするため、リレーションとは別にIDも持つ
    var sessionID: UUID
    var timestamp: Date
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var speed: Double
    var session: RecordingSession?

    init(sessionID: UUID, timestamp: Date, latitude: Double, longitude: Double,
         horizontalAccuracy: Double, speed: Double) {
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed
    }

    var timedCoordinate: TimedCoordinate {
        TimedCoordinate(timestamp: timestamp, coordinate: GeoPoint(latitude: latitude, longitude: longitude))
    }
}

/// Spotifyから取得した生の再生状態。判定ロジックを改良したときに再処理できるよう残しておく
@Model
final class PlaybackSnapshotRecord {
    var observedAt: Date
    /// "track" / "other" / "idle"
    var contentKind: String
    var contentID: String?
    var progressMs: Int
    var isPlaying: Bool
    var session: RecordingSession?

    init(_ snapshot: PlaybackSnapshot) {
        observedAt = snapshot.observedAt
        progressMs = snapshot.progressMs
        isPlaying = snapshot.isPlaying
        switch snapshot.content {
        case .track(let t)?:
            contentKind = "track"
            contentID = t.id
        case .other(let id)?:
            contentKind = "other"
            contentID = id
        case nil:
            contentKind = "idle"
            contentID = nil
        }
    }
}

enum TrackPlayStatus: String, Codable {
    /// 再生中（まだ完走か分からない）
    case playing
    /// 完走が確定し、位置情報との突き合わせ待ち
    case pending
    /// ルートの切り出しまで完了。マップに表示する
    case processed
    /// 突き合わせに失敗（位置情報が足りない等）
    case failed
    /// シーク・スキップ等で記録対象外
    case discarded
}

enum RoadMatchStatus: String, Codable {
    /// すべての区間を道に沿わせた
    case matched
    /// 一部の区間だけ道に沿わせた（残りはGPSのまま）
    case partial
    /// 道に沿う経路が見つからず、GPSのまま
    case unmatched
    /// 短すぎて補正の対象外
    case skipped
}

/// 1回の再生。完走したものだけが pending → processed に進む
@Model
final class TrackPlayRecord {
    @Attribute(.unique) var playID: UUID
    var trackID: String
    var title: String
    var artist: String
    var album: String?
    var durationMs: Int
    var artworkURL: URL?
    var sourceRaw: String

    var statusRaw: String
    var discardReasonRaw: String?
    var observedAt: Date
    var startedAt: Date?
    var endedAt: Date?
    /// [PlayRun] をJSONで保持（SwiftDataの複合型より移行が楽なため）
    var runsData: Data?

    // ステップ4: 位置情報との突き合わせ結果
    /// 表示に使う PlayRoute をJSONで保持（道沿い補正後。補正前はGPSのまま）
    var routeData: Data?
    var distanceMeters: Double?
    var processedAt: Date?
    var failureReason: String?

    // 道沿い補正
    /// 補正前のGPSのままのルート（補正をやめたときや、補正し直すときに使う）
    var rawRouteData: Data?
    var roadMatchRaw: String?
    var roadMatchedAt: Date?

    var session: RecordingSession?

    init(playID: UUID, track: TrackInfo, observedAt: Date) {
        self.playID = playID
        trackID = track.id
        title = track.title
        artist = track.artist
        album = track.album
        durationMs = track.durationMs
        artworkURL = track.artworkURL
        sourceRaw = track.source.rawValue
        statusRaw = TrackPlayStatus.playing.rawValue
        self.observedAt = observedAt
    }

    var status: TrackPlayStatus {
        get { TrackPlayStatus(rawValue: statusRaw) ?? .failed }
        set { statusRaw = newValue.rawValue }
    }

    var discardReason: DiscardReason? {
        get { discardReasonRaw.flatMap(DiscardReason.init(rawValue:)) }
        set { discardReasonRaw = newValue?.rawValue }
    }

    var runs: [PlayRun] {
        get { runsData.flatMap { try? JSONDecoder().decode([PlayRun].self, from: $0) } ?? [] }
        set { runsData = try? JSONEncoder().encode(newValue) }
    }

    var route: PlayRoute? {
        get { routeData.flatMap { try? JSONDecoder().decode(PlayRoute.self, from: $0) } }
        set {
            routeData = newValue.flatMap { try? JSONEncoder().encode($0) }
            distanceMeters = newValue?.distanceMeters
        }
    }

    var rawRoute: PlayRoute? {
        get { rawRouteData.flatMap { try? JSONDecoder().decode(PlayRoute.self, from: $0) } }
        set { rawRouteData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// nil = まだ補正していない
    var roadMatch: RoadMatchStatus? {
        get { roadMatchRaw.flatMap(RoadMatchStatus.init(rawValue:)) }
        set { roadMatchRaw = newValue?.rawValue }
    }

    var trackInfo: TrackInfo {
        TrackInfo(id: trackID, title: title, artist: artist, album: album, durationMs: durationMs,
                  artworkURL: artworkURL, source: MusicSourceKind(rawValue: sourceRaw) ?? .spotify)
    }
}

enum PersistenceSchema {
    static let models: [any PersistentModel.Type] = [
        RecordingSession.self, LocationSample.self, PlaybackSnapshotRecord.self, TrackPlayRecord.self,
    ]
}
