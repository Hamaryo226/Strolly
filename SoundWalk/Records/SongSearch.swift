import AppIntents
import CoreLocation
import CoreSpotlight
import Foundation
import MapKit
import SoundWalkCore
import SwiftData

/// Siri・Spotlight で記録した曲を探す。
/// - Spotlight: 記録した曲を、曲名・アーティスト・聴いた日・場所の名前で探せるようにする（`IndexedEntity`。iOS 18 から）
/// - Siri・ショートカット: 「Footnote で昨日聴いた曲」で、その日に記録した曲を答える。曲を選ぶと、その日の地図を開く
@MainActor
enum RecordStore {
    /// アプリの記録（起動したときに入れる。Siri から呼ばれたときも、アプリは起動してから意図を動かす）
    static var container: ModelContainer?
    static weak var model: AppModel?
}

/// 記録した1曲
struct PlayedSongEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "記録した曲"
    static let defaultQuery = PlayedSongQuery()

    let id: String
    @Property(title: "曲名") var title: String
    @Property(title: "アーティスト") var artist: String
    @Property(title: "聴いた日時") var heardAt: Date
    @Property(title: "場所") var place: String?
    let artworkURL: URL?

    var displayRepresentation: DisplayRepresentation {
        let when = heardAt.formatted(.dateTime.month().day().hour().minute())
        return DisplayRepresentation(title: "\(title)",
                                     subtitle: "\(artist)・\([when, place].compactMap { $0 }.joined(separator: "・"))",
                                     image: artworkURL.map { .init(url: $0) })
    }

    init(play: TrackPlayRecord, place: String?) {
        id = play.playID.uuidString
        artworkURL = play.artworkURL
        title = play.title
        artist = play.artist
        heardAt = play.startedAt ?? play.observedAt
        self.place = place
    }
}

@available(iOS 18.0, *)
extension PlayedSongEntity: IndexedEntity {}

struct PlayedSongQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlayedSongEntity] {
        let ids = identifiers.compactMap(UUID.init(uuidString:))
        guard let context = RecordStore.container?.mainContext else { return [] }
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { ids.contains($0.playID) }))) ?? []
        return plays.map { PlayedSongEntity(play: $0, place: PlaceNames.cached(for: $0)) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlayedSongEntity] {
        guard let context = RecordStore.container?.mainContext else { return [] }
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed
                && ($0.title.localizedStandardContains(string) || $0.artist.localizedStandardContains(string)) },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = 30
        let plays = (try? context.fetch(descriptor)) ?? []
        return plays.map { PlayedSongEntity(play: $0, place: PlaceNames.cached(for: $0)) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlayedSongEntity] {
        guard let context = RecordStore.container?.mainContext else { return [] }
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                          sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = 20
        return ((try? context.fetch(descriptor)) ?? []).map { PlayedSongEntity(play: $0, place: PlaceNames.cached(for: $0)) }
    }
}

/// 曲を選んだとき（Spotlight・Siri）: その日の地図を開く
struct OpenPlayedSongIntent: OpenIntent {
    static let title: LocalizedStringResource = "記録した曲を地図で開く"

    @Parameter(title: "曲")
    var target: PlayedSongEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        RecordStore.model?.mapDayRequest = target.heardAt
        return .result()
    }
}

/// いつ聴いた曲か
enum HeardDay: String, AppEnum {
    case today, yesterday

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "日"
    static let caseDisplayRepresentations: [HeardDay: DisplayRepresentation] = [
        .today: "今日", .yesterday: "昨日",
    ]

    var date: Date {
        let today = Calendar.current.startOfDay(for: Date())
        return self == .today ? today : Calendar.current.date(byAdding: .day, value: -1, to: today) ?? today
    }
}

/// 「Footnote で昨日聴いた曲」: その日に記録した曲を答える
struct SongsHeardIntent: AppIntent {
    static let title: LocalizedStringResource = "聴いた曲を調べる"
    static let description = IntentDescription("その日に、歩きながら最後まで聴いた曲を答えます")

    @Parameter(title: "日", default: .today)
    var day: HeardDay

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[PlayedSongEntity]> & ProvidesDialog {
        guard let context = RecordStore.container?.mainContext else {
            return .result(value: [], dialog: "記録を読めませんでした")
        }
        let start = day.date
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end },
            sortBy: [SortDescriptor(\.observedAt)]))) ?? []
        let entities = plays.map { PlayedSongEntity(play: $0, place: PlaceNames.cached(for: $0)) }
        let label = HeardDay.caseDisplayRepresentations[day].map { String(localized: $0.title) } ?? ""
        guard !plays.isEmpty else {
            return .result(value: entities, dialog: "\(label)記録した曲はありません")
        }
        let names = plays.prefix(5).map { "\($0.title)（\($0.artist)）" }.joined(separator: "、")
        let more = plays.count > 5 ? "ほか\(plays.count - 5)曲" : ""
        return .result(value: entities, dialog: "\(label)は\(plays.count)曲聴きました。\(names)\(more)")
    }
}

struct FootnoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SongsHeardIntent(),
                    phrases: ["\(.applicationName)で\(\.$day)聴いた曲", "\(.applicationName)の\(\.$day)の曲"],
                    shortTitle: "聴いた曲を調べる",
                    systemImageName: "music.note.list")
    }
}

/// 曲を聴いた場所の名前（ルートの真ん中の地点。約1km の升目ごとに地図で調べて、端末に覚える）
@MainActor
enum PlaceNames {
    private static var names: [String: String] = load()
    private static let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("PlaceNames.json")

    nonisolated static func key(for point: GeoPoint) -> String {
        "\(Int((point.latitude * 100).rounded())):\(Int((point.longitude * 100).rounded()))"
    }

    /// ルートの真ん中の地点（ルートを読むので重い。多くの曲では裏で `middlePoints` を使う）
    nonisolated static func middle(of routeData: Data?) -> GeoPoint? {
        guard let routeData, let route = try? JSONDecoder().decode(PlayRoute.self, from: routeData) else { return nil }
        let points = route.segments.flatMap(\.points)
        return points.isEmpty ? nil : points[points.count / 2].coordinate
    }

    static func cached(for play: TrackPlayRecord) -> String? {
        middle(of: play.routeData).flatMap { names[key(for: $0)] }
    }

    static func cached(at point: GeoPoint?) -> String? {
        point.flatMap { names[key(for: $0)] }
    }

    /// まだ名前の分からない場所を調べる（地図の問い合わせは数に限りがあるので、1回に count か所まで）
    static func resolve(_ points: [GeoPoint], count: Int = 20) async {
        var done = 0
        for p in points where done < count {
            let key = key(for: p)
            guard names[key] == nil else { continue }
            done += 1
            if let name = await lookUp(CLLocation(latitude: p.latitude, longitude: p.longitude)) {
                names[key] = name
            }
        }
        if done > 0 { save() }
    }

    private static func lookUp(_ location: CLLocation) async -> String? {
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location),
                  let item = try? await request.mapItems.first else { return nil }
            return item.addressRepresentations?.cityWithContext ?? item.name
        } else {
            guard let mark = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "ja_JP")).first
            else { return nil }
            return [mark.locality, mark.subLocality].compactMap { $0 }.joined()
        }
    }

    private static func load() -> [String: String] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func save() {
        guard let fileURL else { return }
        try? JSONEncoder().encode(names).write(to: fileURL, options: .atomic)
    }
}

/// 記録した曲を Spotlight に載せる（起動したとき・曲を記録し終えたとき。新しい500曲まで）
@MainActor
enum SpotlightIndexer {
    private static var task: Task<Void, Never>?

    static func reindex() {
        guard #available(iOS 18.0, *), task == nil, let context = RecordStore.container?.mainContext else { return }
        task = Task {
            defer { task = nil }
            // 起動の邪魔をしない
            try? await Task.sleep(for: .seconds(5))
            let processed = TrackPlayStatus.processed.rawValue
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                              sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
            descriptor.fetchLimit = 500
            let plays = (try? context.fetch(descriptor)) ?? []
            // ルートを読むのは重いので裏で
            let routeData = plays.map(\.routeData)
            let middles = await Task.detached(priority: .utility) { routeData.map(PlaceNames.middle(of:)) }.value
            await PlaceNames.resolve(middles.compactMap { $0 })
            let entities = zip(plays, middles).map { PlayedSongEntity(play: $0, place: PlaceNames.cached(at: $1)) }
            try? await CSSearchableIndex.default().indexAppEntities(entities)
        }
    }
}
