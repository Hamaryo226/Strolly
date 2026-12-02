import Foundation
import SoundWalkCore
import SwiftData

/// 画面や共有に渡す曲の情報。SwiftData のモデルやルートのデータは保持しない。
struct DayRecordPlay: Identifiable, Sendable {
    let playID: UUID
    let trackID: String
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int
    let artworkURL: URL?
    let startedAt: Date?
    let endedAt: Date?
    let distanceMeters: Double?
    var id: UUID { playID }

    init(_ play: TrackPlayRecord) {
        playID = play.playID
        trackID = play.trackID
        title = play.title
        artist = play.artist
        album = play.album
        durationMs = play.durationMs
        artworkURL = play.artworkURL
        startedAt = play.startedAt
        endedAt = play.endedAt
        distanceMeters = play.distanceMeters
    }
}

struct DayRecordSnapshot: Sendable {
    var plays: [DayRecordPlay] = []
    var distanceMeters = 0.0
    var startedAt: Date?
    var endedAt: Date?
    var hasCatalogTracks = false

    static func load(day: Date, in context: ModelContext) throws -> Self {
        try Task.checkCancellation()
        var descriptor = descriptor(for: day)
        descriptor.propertiesToFetch = [\.playID, \.trackID, \.title, \.artist, \.album, \.durationMs,
                                        \.artworkURL, \.startedAt, \.endedAt, \.distanceMeters]
        var record = Self()
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 256) { play in
            let entry = DayRecordPlay(play)
            record.plays.append(entry)
            record.distanceMeters += entry.distanceMeters ?? 0
            if let start = entry.startedAt { record.startedAt = min(record.startedAt ?? start, start) }
            if let end = entry.endedAt { record.endedAt = max(record.endedAt ?? end, end) }
            if !record.hasCatalogTracks { record.hasCatalogTracks = MusicLinks.isCatalogID(entry.trackID) }
        }
        return record
    }

    /// 地図・共有には描画用の線を、写真の検索には時刻の範囲を渡す。
    func mapRoutes(day: Date, in context: ModelContext) throws -> [DayRoute] {
        var routes: [DayRoute] = []
        try forEachRoute(day: day, in: context) { index, route in
            guard let first = route.segments.lazy.compactMap({ $0.points.first }).first else { return }
            var start = first.timestamp
            var end = first.timestamp
            let lines = try route.segments.compactMap { segment -> [GeoPoint]? in
                try Task.checkCancellation()
                let coordinates = segment.points.map { point in
                    start = min(start, point.timestamp)
                    end = max(end, point.timestamp)
                    return point.coordinate
                }
                guard coordinates.count >= 2 else { return nil }
                return try LineSimplifier.simplify(coordinates, toleranceMeters: 3) {
                    try Task.checkCancellation()
                }
            }
            routes.append(DayRoute(id: plays[index].playID, colorIndex: index, lines: lines, timeRange: start...end))
        }
        return routes
    }

    func replayItems(day: Date, in context: ModelContext) throws -> [ReplayItem] {
        var items: [ReplayItem] = []
        try forEachRoute(day: day, in: context) { index, route in
            items.append(ReplayItem(play: plays[index], colorIndex: index, points: Self.orderedPoints(in: route)))
        }
        return items
    }

    /// 写真の時刻がルートと重なったときだけ、照合する曲の座標を読む。
    static func routePoints(for id: UUID, in context: ModelContext) throws -> [TimedCoordinate] {
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.playID == id && $0.statusRaw == processed
        })
        descriptor.fetchLimit = 1
        descriptor.includePendingChanges = false
        descriptor.propertiesToFetch = [\.routeData]
        guard let route = try decodeRoute(context.fetch(descriptor).first?.routeData, using: JSONDecoder()) else { return [] }
        return orderedPoints(in: route)
    }

    private static func orderedPoints(in route: PlayRoute) -> [TimedCoordinate] {
        var points = route.segments.flatMap(\.points)
        points.sort { $0.timestamp < $1.timestamp }
        return points
    }

    private static func decodeRoute(_ data: Data?, using decoder: JSONDecoder) -> PlayRoute? {
        guard let data, let route = try? decoder.decode(PlayRoute.self, from: data),
              route.segments.reduce(0, { $0 + $1.points.count }) >= 2 else { return nil }
        return route
    }

    /// 書き出しを頼まれたときだけ、区間とタイムスタンプ付きの元のルートから GPX を作る。
    func writeGPX(day: Date, in context: ModelContext) throws -> URL {
        try Task.checkCancellation()
        let stamp = day.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())

        // 複数のウィンドウで同じ日を共有しても、互いのファイルを上書きしない。
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Strolly-GPX-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent("Strolly-\(stamp).gpx")
        do {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let file = try FileHandle(forWritingTo: url)
            do {
                try GPXWriter.write(to: file, name: "Strolly \(stamp)") { append in
                    var hasRoute = false
                    try forEachRoute(day: day, in: context) { index, route in
                        let entry = plays[index]
                        try append(GPXWriter.Track(name: "\(entry.title) — \(entry.artist)", route: route))
                        hasRoute = true
                    }
                    guard hasRoute else { throw CocoaError(.fileReadNoSuchFile) }
                }
            } catch {
                try? file.close()
                throw error
            }
            try file.close()
            try Task.checkCancellation()
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func forEachRoute(day: Date, in context: ModelContext, _ visit: (Int, PlayRoute) throws -> Void) throws {
        guard !plays.isEmpty else { return }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let decoder = JSONDecoder()
        let batchSize = 128
        for start in stride(from: 0, to: plays.count, by: batchSize) {
            try Task.checkCancellation()
            try autoreleasepool {
                // 同じ時刻の曲があっても、記録画面に表示した順番で渡す。
                let range = start..<min(start + batchSize, plays.count)
                let ids = plays[range].map(\.playID)
                let reader = ModelContext(context.container)
                let rows = try TrackPlayRecord.processedRecords(withIDs: ids,
                    fetching: [\.playID, \.observedAt, \.routeData], in: reader)
                let routes = Dictionary(uniqueKeysWithValues: rows.map { ($0.playID, $0) })
                for index in range {
                    try Task.checkCancellation()
                    guard let row = routes[plays[index].playID], row.observedAt >= day, row.observedAt < end,
                          let route = Self.decodeRoute(row.routeData, using: decoder) else { continue }
                    try visit(index, route)
                }
            }
        }
    }

    private static func descriptor(for day: Date) -> FetchDescriptor<TrackPlayRecord> {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= day && $0.observedAt < end },
            sortBy: [SortDescriptor(\.observedAt)]
        )
        descriptor.includePendingChanges = false
        return descriptor
    }
}

/// 1曲のルートのプレビュー。
struct DayRoute: Sendable {
    let id: UUID
    let colorIndex: Int
    /// 点を減らした線（画像に描く）
    let lines: [[GeoPoint]]
    let timeRange: ClosedRange<Date>
}

/// たどり直す1曲（時刻順の点）。
struct ReplayItem: Sendable {
    let play: DayRecordPlay
    let colorIndex: Int
    let points: [TimedCoordinate]
}
