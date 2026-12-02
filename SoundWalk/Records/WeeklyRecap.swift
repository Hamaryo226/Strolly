import Foundation
import SoundWalkCore
import SwiftData

enum RecapPeriod: CaseIterable, Sendable {
    case week, month, year

    var label: String {
        switch self {
        case .week: return "週"
        case .month: return "月"
        case .year: return "年"
        }
    }

    var component: Calendar.Component {
        switch self {
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    /// date を含む期間の始まり（週は月曜から）
    func start(of date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar.dateInterval(of: component, for: date)?.start ?? Calendar.current.startOfDay(for: date)
    }

    func end(from start: Date) -> Date {
        Calendar.current.date(byAdding: component, value: 1, to: start) ?? start
    }

    func title(_ start: Date) -> String {
        switch self {
        case .week:
            let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
            return "\(start.formatted(.dateTime.month().day()))〜\(end.formatted(.dateTime.month().day()))"
        case .month:
            return start.formatted(.dateTime.year().month())
        case .year:
            return start.formatted(.dateTime.year())
        }
    }
}

/// 1つの期間（週・月・年）の集計
struct WeeklyRecap: Sendable {
    private struct SongTotal {
        let title: String
        let artist: String
        let artworkURL: URL?
        let firstAt: Date
        var firstHeardAt: Date
        var firstHeardIndex: Int
        var playIDs: [UUID] = []
        var count: Int { playIDs.count }

        init(_ record: TrackPlayRecord, index: Int) {
            title = record.title
            artist = record.artist
            artworkURL = record.artworkURL
            firstAt = record.observedAt
            firstHeardAt = firstAt
            firstHeardIndex = index
        }

        mutating func include(_ playID: UUID, at observedAt: Date, index: Int) {
            playIDs.append(playID)
            if observedAt < firstHeardAt {
                firstHeardAt = observedAt
                firstHeardIndex = index
            }
        }
    }

    private struct ArtistTotal {
        struct Track {
            let artworkURL: URL?
            var count = 0
        }

        var count = 0
        var tracks: [String: Track] = [:]

        mutating func include(_ trackID: String, artworkURL: @autoclosure () -> URL?) {
            count += 1
            tracks[trackID, default: Track(artworkURL: artworkURL())].count += 1
        }

        func rank(name: String) -> TopArtist {
            let track = tracks.max { a, b in
                if a.value.count != b.value.count { return a.value.count < b.value.count }
                return a.key > b.key
            }
            return TopArtist(name: name, count: count, trackID: track?.key, artworkURL: track?.value.artworkURL)
        }
    }

    struct TopSong: Sendable {
        let title: String
        let artist: String
        let artworkURL: URL?
        let count: Int
        let trackID: String
    }

    /// よく聴いたアーティスト（写真はカタログの曲から読むので、いちばん聴いたその人の曲を持つ）
    struct TopArtist: Sendable {
        let name: String
        let count: Int
        let trackID: String?
        let artworkURL: URL?
    }

    let period: RecapPeriod
    let weekStart: Date
    let songCount: Int
    let distanceMeters: Double
    let walkDays: Int
    let topSongs: [TopSong]
    let topArtist: String?
    /// よく聴いたアーティスト（多い順に3人まで）
    let topArtists: [TopArtist]
    /// 曲ごとの聴いた回数（多い順。共有の画像のジャンルを、カタログの曲から数える）
    let trackPlays: [(id: String, count: Int)]
    let bestDay: (day: Date, meters: Double)?
    let uniqueSongCount: Int

    var isEmpty: Bool { songCount == 0 }
    var title: String { period.title(weekStart) }

    static func load(period: RecapPeriod, start weekStart: Date, context: ModelContext) throws -> (recap: Self, routes: RouteSource) {
        try Task.checkCancellation()
        let end = period.end(from: weekStart)
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= weekStart && $0.observedAt < end })
        descriptor.propertiesToFetch = [\.playID, \.trackID, \.title, \.artist, \.artworkURL, \.observedAt, \.distanceMeters]
        descriptor.includePendingChanges = false

        let calendar = Calendar.current
        var count = 0
        var distance = 0.0
        var perDay: [Date: Double] = [:]
        var songs: [String: SongTotal] = [:]
        var artists: [String: ArtistTotal] = [:]
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 256) { record in
            let observedAt = record.observedAt
            let trackID = record.trackID
            let meters = record.distanceMeters ?? 0
            distance += meters
            perDay[calendar.startOfDay(for: observedAt), default: 0] += meters
            songs[trackID, default: SongTotal(record, index: count)].include(record.playID, at: observedAt, index: count)
            artists[record.artist, default: ArtistTotal()].include(trackID, artworkURL: record.artworkURL)
            count += 1
        }
        try Task.checkCancellation()

        let bestDay = perDay.max { a, b in
            if a.value != b.value { return a.value < b.value }
            return a.key < b.key
        }.map { ($0.key, $0.value) }
        // 地図と共有の画像は全曲を一色で描く。曲の初回再生順と線の中身を保つ。
        let orderedSongs = songs.values.sorted {
            ($0.firstHeardAt, $0.firstHeardIndex) < ($1.firstHeardAt, $1.firstHeardIndex)
        }
        var order: [UUID: Int] = [:]
        order.reserveCapacity(count)
        for song in orderedSongs {
            try Task.checkCancellation()
            for id in song.playIDs { order[id] = order.count }
        }
        let rankedSongs = songs.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            if a.value.firstAt != b.value.firstAt { return a.value.firstAt > b.value.firstAt }
            return a.key < b.key
        }
        let topSongs = rankedSongs.prefix(5).map { id, song in
            TopSong(title: song.title, artist: song.artist, artworkURL: song.artworkURL, count: song.count, trackID: id)
        }

        let rankedArtists = artists.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            return a.key < b.key
        }.prefix(3)
        let topArtists = rankedArtists.map { $0.value.rank(name: $0.key) }
        let recap = WeeklyRecap(period: period, weekStart: weekStart, songCount: count, distanceMeters: distance,
                                walkDays: perDay.count, topSongs: topSongs, topArtist: topArtists.first?.name,
                                topArtists: topArtists, trackPlays: rankedSongs.map { ($0.key, $0.value.count) },
                                bestDay: bestDay, uniqueSongCount: songs.count)
        return (recap, RouteSource(start: weekStart, end: end, order: order))
    }

    /// 集計に含まれた再生だけを読み、曲順と再生順を保つ。表示と共有で同じ座標を使う。
    struct RouteSource: Sendable {
        enum Update: Equatable, Sendable {
            case unchanged, routes, recap
        }

        struct Geometry: Sendable {
            let id = UUID()
            let lines: [[GeoPoint]]
            fileprivate let start: Date
            fileprivate let end: Date
            fileprivate let order: [UUID: Int]
            /// 各再生の線の範囲。座標本体は lines に一度だけ持つ。
            fileprivate let offsets: [Int]

            fileprivate func lines(at index: Int) -> ArraySlice<[GeoPoint]> {
                lines[offsets[index]..<offsets[index + 1]]
            }
        }

        fileprivate let start: Date
        fileprivate let end: Date
        fileprivate let order: [UUID: Int]

        func updateNeeded(summaryChanges: Set<UUID>?, mapChanges: Set<UUID>?, in context: ModelContext) throws -> Update {
            guard let summaryChanges else { return .recap }
            if try includesAny(summaryChanges, in: context) { return .recap }
            guard let mapChanges else { return .routes }
            return try includesAny(mapChanges.subtracting(summaryChanges), in: context) ? .routes : .unchanged
        }

        private func includesAny(_ ids: Set<UUID>, in context: ModelContext) throws -> Bool {
            guard !ids.isEmpty else { return false }
            try Task.checkCancellation()
            // 読み込み後に削除された曲や、処理済みから外れた曲も拾う。
            if ids.contains(where: { order[$0] != nil }) { return true }
            let playIDs = Array(ids)
            let start = start, end = end
            let processed = TrackPlayStatus.processed.rawValue
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                playIDs.contains($0.playID) && $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end
            })
            descriptor.fetchLimit = 1
            descriptor.includePendingChanges = false
            return try !context.fetchIdentifiers(descriptor).isEmpty
        }

        func load(in context: ModelContext) throws -> [[GeoPoint]] {
            try geometry(in: context).lines
        }

        func geometry(updating previous: Geometry? = nil, changes: Set<UUID>? = nil, in context: ModelContext) throws -> Geometry {
            try Task.checkCancellation()
            if let previous, previous.start == start, previous.end == end, let changes,
               let updated = try updating(previous, with: changes, in: context) {
                return updated
            }
            guard !order.isEmpty else { return makeGeometry(lines: [], offsets: [0]) }
            let descriptor = routeDescriptor
            let decoder = JSONDecoder()
            var routes = Array(repeating: [[GeoPoint]](), count: order.count)
            try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 64) { record in
                guard let index = order[record.playID] else { return }
                routes[index] = Self.decode(record.routeData, with: decoder)
            }
            return try pack { routes[$0] }
        }

        private func updating(_ previous: Geometry, with changes: Set<UUID>, in context: ModelContext) throws -> Geometry? {
            let sameOrder = previous.order == order
            var changedIDs = Set(changes.filter { order[$0] != nil })
            if !sameOrder {
                for id in order.keys where previous.order[id] == nil {
                    changedIDs.insert(id)
                    if changedIDs.count > RecordChanges.mapPlayLimit { return nil }
                }
            }
            guard changedIDs.count <= RecordChanges.mapPlayLimit else { return nil }
            if sameOrder && changedIDs.isEmpty { return previous }

            let decoder = JSONDecoder()
            var replacements: [Int: [[GeoPoint]]] = [:]
            // 消えたり線が空になったりした再生も、古い線を取り除く。
            for id in changedIDs {
                if let index = order[id] { replacements[index] = [] }
            }
            if !changedIDs.isEmpty {
                let records = try TrackPlayRecord.processedRecords(withIDs: Array(changedIDs),
                    fetching: [\.playID, \.observedAt, \.routeData], in: context)
                for record in records {
                    try Task.checkCancellation()
                    if record.observedAt >= start, record.observedAt < end, let index = order[record.playID] {
                        replacements[index] = Self.decode(record.routeData, with: decoder)
                    }
                }
            }
            if sameOrder {
                guard replacements.contains(where: { !$0.value.elementsEqual(previous.lines(at: $0.key)) }) else { return previous }
                return try pack { replacements[$0]?[...] ?? previous.lines(at: $0) }
            }

            var oldIndices = Array<Int?>(repeating: nil, count: order.count)
            for (id, index) in order { oldIndices[index] = previous.order[id] }
            return try pack { index in
                if let replacement = replacements[index] { return replacement[...] }
                if let oldIndex = oldIndices[index] { return previous.lines(at: oldIndex) }
                return []
            }
        }

        private var routeDescriptor: FetchDescriptor<TrackPlayRecord> {
            let start = start, end = end
            let processed = TrackPlayStatus.processed.rawValue
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end && $0.routeData != nil
            })
            descriptor.propertiesToFetch = [\.playID, \.routeData]
            descriptor.includePendingChanges = false
            return descriptor
        }

        private func pack<Lines: Collection>(_ linesAt: (Int) -> Lines) throws -> Geometry where Lines.Element == [GeoPoint] {
            var offsets = [0]
            offsets.reserveCapacity(order.count + 1)
            var lines: [[GeoPoint]] = []
            for index in 0..<order.count {
                try Task.checkCancellation()
                lines.append(contentsOf: linesAt(index))
                offsets.append(lines.count)
            }
            return makeGeometry(lines: lines, offsets: offsets)
        }

        private func makeGeometry(lines: [[GeoPoint]], offsets: [Int]) -> Geometry {
            Geometry(lines: lines, start: start, end: end, order: order, offsets: offsets)
        }

        private static func decode(_ data: Data?, with decoder: JSONDecoder) -> [[GeoPoint]] {
            guard let data, let route = try? decoder.decode(RouteLines.self, from: data) else { return [] }
            return route.lines
        }
    }

    private struct RouteLines: Decodable {
        private enum RouteKey: String, CodingKey { case segments }
        private enum SegmentKey: String, CodingKey { case points }
        private enum PointKey: String, CodingKey { case coordinate }
        private enum CoordinateKey: String, CodingKey { case latitude, longitude }

        let lines: [[GeoPoint]]

        // 地図を描く処理なので、時刻や再生位置を展開せず座標だけを取り出す。
        init(from decoder: Decoder) throws {
            let route = try decoder.container(keyedBy: RouteKey.self)
            var segments = try route.nestedUnkeyedContainer(forKey: .segments)
            var lines: [[GeoPoint]] = []
            while !segments.isAtEnd {
                let segment = try segments.nestedContainer(keyedBy: SegmentKey.self)
                var points = try segment.nestedUnkeyedContainer(forKey: .points)
                var line: [GeoPoint] = []
                line.reserveCapacity(points.count ?? 0)
                while !points.isAtEnd {
                    let point = try points.nestedContainer(keyedBy: PointKey.self)
                    let coordinate = try point.nestedContainer(keyedBy: CoordinateKey.self, forKey: .coordinate)
                    let latitude = try coordinate.decode(Double.self, forKey: .latitude)
                    let longitude = try coordinate.decode(Double.self, forKey: .longitude)
                    line.append(GeoPoint(latitude: latitude, longitude: longitude))
                }
                if line.count >= 2 { lines.append(line) }
            }
            self.lines = lines
        }
    }
}
