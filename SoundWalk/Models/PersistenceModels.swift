import Foundation
import SwiftData
import SoundWalkCore

/// 記録1回分。常時記録では、アプリが記録を続けていた1回分（起動・再起動ごとに1つ）
@Model
final class RecordingSession {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var endedAt: Date?

    // 旧ストアの再生状態はリレーションに残っているため、削除時も一緒に消す。
    @Relationship(deleteRule: .cascade, inverse: \PlaybackSnapshotRecord.session)
    var snapshots: [PlaybackSnapshotRecord] = []

    @Relationship(deleteRule: .cascade, inverse: \TrackPlayRecord.session)
    var plays: [TrackPlayRecord] = []

    init(id: UUID = UUID(), startedAt: Date) {
        self.id = id
        self.startedAt = startedAt
    }

    func deleteWithInputs(in context: ModelContext) throws -> [UUID] {
        let sessionID = id
        let samples = FetchDescriptor<LocationSample>(predicate: #Predicate { $0.sessionID == sessionID })
        let snapshots = FetchDescriptor<PlaybackSnapshotRecord>(predicate: #Predicate { $0.sessionID == sessionID })
        var recordedPlays = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.sessionID == sessionID })
        recordedPlays.propertiesToFetch = [\.playID]
        var removedPlayIDs = plays.map(\.playID)
        for sample in try context.fetch(samples) { context.delete(sample) }
        for snapshot in try context.fetch(snapshots) { context.delete(snapshot) }
        for play in try context.fetch(recordedPlays) {
            removedPlayIDs.append(play.playID)
            context.delete(play)
        }
        context.delete(self)
        return removedPlayIDs
    }
}

@Model
final class LocationSample {
    @available(iOS 18, macOS 15, *)
    #Index<LocationSample>([\.sessionID, \.timestamp], [\.timestamp])

    private static var locationIndexesHash: String? {
        if #available(iOS 18, macOS 15, *) { return "locationSessionAndDateIndexes" }
        return nil
    }

    /// 保存のたびに過去の位置を読み直さず、セッションと時刻で必要な範囲だけを引く。
    @Attribute(hashModifier: LocationSample.locationIndexesHash)
    var sessionID: UUID
    var timestamp: Date
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var speed: Double
    /// 同じセッションの追記ファイルを復元するとき、保存済みの位置を見分ける。
    var journalRevision: Int?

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

/// 読み取った生の再生状態。判定ロジックを改良したときに再処理できるよう残しておく
@Model
final class PlaybackSnapshotRecord {
    @available(iOS 18, macOS 15, *)
    #Index<PlaybackSnapshotRecord>([\.sessionID, \.observedAt])

    private static var snapshotIndexesHash: String? {
        if #available(iOS 18, macOS 15, *) { return "snapshotSessionAndDateIndex" }
        return nil
    }

    // 旧ストアにも軽量マイグレーションで索引を追加する。
    @Attribute(hashModifier: PlaybackSnapshotRecord.snapshotIndexesHash) var observedAt: Date
    /// "track" / "other" / "idle"
    var contentKind: String
    var contentID: String?
    var progressMs: Int
    var isPlaying: Bool
    /// 新しい入力はIDだけで紐付け、セッション内の再生状態を保存のたびに読み直さない。
    var sessionID: UUID?
    /// 旧ストアの行を読み出すために残す。
    var session: RecordingSession?

    var owningSessionID: UUID? { sessionID ?? session?.id }

    /// バックアップから戻すとき（`RecordBackup`）
    init(sessionID: UUID? = nil, observedAt: Date, contentKind: String, contentID: String?, progressMs: Int, isPlaying: Bool) {
        self.sessionID = sessionID
        self.observedAt = observedAt
        self.contentKind = contentKind
        self.contentID = contentID
        self.progressMs = progressMs
        self.isPlaying = isPlaying
    }

    init(_ snapshot: PlaybackSnapshot, sessionID: UUID) {
        self.sessionID = sessionID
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

enum TrackPlayStatus: String, Codable, Sendable {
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
    @available(iOS 18, macOS 15, *)
    #Index<TrackPlayRecord>([\.statusRaw, \.observedAt], [\.observedAt, \.playID], [\.sessionID],
                            [\.statusRaw, \.trackID, \.observedAt])

    // 索引を使えるOSでは、保存済みのストアにも軽量マイグレーションで索引を追加する。
    private static var recordIndexesHash: String? {
        if #available(iOS 18, macOS 15, *) { return "recordDateHistoryAndTrackIndexes" }
        return nil
    }

    @Attribute(.unique) var playID: UUID
    var trackID: String
    var title: String
    var artist: String
    var album: String?
    var durationMs: Int
    var artworkURL: URL?
    var sourceRaw: String

    @Attribute(hashModifier: TrackPlayRecord.recordIndexesHash) var statusRaw: String
    var discardReasonRaw: String?
    var observedAt: Date
    var startedAt: Date?
    var endedAt: Date?
    /// [PlayRun] をJSONで保持（SwiftDataの複合型より移行が楽なため）
    var runsData: Data?
    /// アプリが止まっていた間の曲を、再生履歴から補った再生（以前の Spotify の版で補ったもの）。
    /// シーク・スキップの有無は確かめられず、0秒から最後まで続けて鳴ったものとして扱う
    var isEstimated: Bool = false
    /// 判定の途中で通信が切れた・アプリが止まったため確かめきれなかった再生を、あとから
    /// 「最近再生した曲」の再生し終えた時刻で、0秒から止まらず最後まで聴いたと確かめられたもの。
    /// 途中の位置は、止まっていた前後の記録（どの記録の回のものでも）からつなぐ
    var isRecovered: Bool = false
    /// 電車に乗っていた区間を線路に合わせた数（0なら電車の区間なし）
    var railStretchCount: Int = 0
    /// 電車の区間を見分けたか（この機能より前に補正したルートを見分け直すため）
    var railChecked: Bool = false

    // ステップ4: 位置情報との突き合わせ結果
    /// 表示に使う PlayRoute をJSONで保持（道沿い補正後。補正前はGPSのまま）
    var routeData: Data?
    // 近隣検索の候補を絞るための表示ルートの範囲。既存の記録は読み取った時点で補う。
    var routeBoundsSource: Date?
    var routeSouth: Double?
    var routeWest: Double?
    var routeNorth: Double?
    var routeEast: Double?
    var distanceMeters: Double?
    var processedAt: Date?
    var failureReason: String?

    // 道沿い補正
    /// 補正前のGPSのままのルート（補正をやめたときや、補正し直すときに使う）
    var rawRouteData: Data?
    var roadMatchRaw: String?
    var roadMatchedAt: Date?
    /// 再生した時間帯の歩数と動きの種類（iPhone の記録は7日で消えるので、処理したときに写しておく）
    var motionData: Data?

    /// 新しい再生はIDで位置記録と紐付ける。
    var sessionID: UUID?
    /// 旧ストアの再生はリレーションからセッションを引く。
    var session: RecordingSession?

    var owningSessionID: UUID? { sessionID ?? session?.id }

    init(playID: UUID, track: TrackInfo, observedAt: Date, sessionID: UUID? = nil) {
        self.playID = playID
        self.sessionID = sessionID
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
            storeRoute(newValue.flatMap { try? JSONEncoder().encode($0) }, decoded: newValue)
        }
    }

    var routeBoundsRevision: Date { roadMatchedAt ?? processedAt ?? .distantPast }

    /// 表示する再生が決まっているときは、状態の索引を走査せず一意の再生IDから引く。
    static func processedRecords(withIDs ids: [UUID], fetching properties: [PartialKeyPath<TrackPlayRecord>],
                                 in context: ModelContext) throws -> [TrackPlayRecord] {
        guard !ids.isEmpty else { return [] }
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { ids.contains($0.playID) })
        descriptor.propertiesToFetch = properties + [\.statusRaw]
        descriptor.includePendingChanges = false
        return try context.fetch(descriptor).filter { $0.statusRaw == processed }
    }

    func storeRoute(_ data: Data?, decoded route: PlayRoute?) {
        storeRoute(data, distance: route?.distanceMeters, bounds: data == nil ? nil : route?.bounds)
    }

    func storeRoute(_ data: Data?, distance: Double?, bounds: (southWest: GeoPoint, northEast: GeoPoint)?) {
        routeData = data
        distanceMeters = distance
        storeRouteBounds(bounds)
    }

    func storeRouteBounds(_ bounds: (southWest: GeoPoint, northEast: GeoPoint)?) {
        routeBoundsSource = routeBoundsRevision
        routeSouth = bounds?.southWest.latitude
        routeWest = bounds?.southWest.longitude
        routeNorth = bounds?.northEast.latitude
        routeEast = bounds?.northEast.longitude
    }

    var motion: MotionTimeline? {
        get { motionData.flatMap { try? JSONDecoder().decode(MotionTimeline.self, from: $0) } }
        set { motionData = newValue.flatMap { try? JSONEncoder().encode($0) } }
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
                  artworkURL: artworkURL, source: MusicSourceKind(rawValue: sourceRaw) ?? .appleMusic)
    }
}

enum PersistenceSchema {
    static let models: [any PersistentModel.Type] = [
        RecordingSession.self, LocationSample.self, PlaybackSnapshotRecord.self, TrackPlayRecord.self,
    ]
}
