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

    static func availableContainer() async -> ModelContainer? {
        if let container { return container }
        return await ApplicationStartup.shared.waitUntilReady()?.container
    }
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

    fileprivate init(match: RecordedSongSearch.Match, place: String?) {
        id = match.id.uuidString
        artworkURL = match.artworkURL
        title = match.title
        artist = match.artist
        heardAt = match.heardAt
        self.place = place
    }
}

@available(iOS 18.0, *)
extension PlayedSongEntity: IndexedEntity {}

struct PlayedSongQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlayedSongEntity] {
        let ids = identifiers.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else { return [] }
        return await Self.read(.identifiers(ids)) ?? []
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlayedSongEntity] {
        await Self.read(.text(string)) ?? []
    }

    @MainActor
    func suggestedEntities() async throws -> [PlayedSongEntity] {
        await Self.read(.suggested) ?? []
    }

    @MainActor
    fileprivate static func read(_ filter: RecordedSongSearch.Filter) async -> [PlayedSongEntity]? {
        guard let container = await RecordStore.availableContainer() else { return nil }
        let worker = Task.detached(priority: .userInitiated) { try RecordedSongSearch.read(filter, in: container) }
        let matches = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, let matches else { return [] }
        return matches.map { PlayedSongEntity(match: $0, place: PlaceNames.cached(at: $0.point)) }
    }
}

/// 曲を選んだとき（Spotlight・Siri）: その日の地図を開く
struct OpenPlayedSongIntent: OpenIntent {
    static let title: LocalizedStringResource = "記録した曲を地図で開く"

    @Parameter(title: "曲")
    var target: PlayedSongEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let services = await ApplicationStartup.shared.waitUntilReady()
        services?.model.mapDayRequest = target.heardAt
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
        let start = day.date
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        guard let entities = await PlayedSongQuery.read(.day(DateInterval(start: start, end: end))) else {
            return .result(value: [], dialog: "記録を読めませんでした")
        }
        let label = HeardDay.caseDisplayRepresentations[day].map { String(localized: $0.title) } ?? ""
        guard !entities.isEmpty else {
            return .result(value: entities, dialog: "\(label)記録した曲はありません")
        }
        let names = entities.prefix(5).map { "\($0.title)（\($0.artist)）" }.joined(separator: "、")
        let more = entities.count > 5 ? "ほか\(entities.count - 5)曲" : ""
        return .result(value: entities, dialog: "\(label)は\(entities.count)曲聴きました。\(names)\(more)")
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

    nonisolated static func key(for point: GeoPoint) -> String? {
        guard (-90...90).contains(point.latitude), (-180...180).contains(point.longitude) else { return nil }
        return "\(Int((point.latitude * 100).rounded())):\(Int((point.longitude * 100).rounded()))"
    }

    /// ルートの真ん中の地点。Spotlight では計算した地点を保存して再利用する。
    nonisolated static func middle(of routeData: Data?) -> GeoPoint? {
        SpotlightRoutePoints.middle(of: routeData)
    }

    static func cached(at point: GeoPoint?) -> String? {
        point.flatMap(key(for:)).flatMap { names[$0] }
    }

    /// まだ名前の分からない場所を調べる（地図の問い合わせは数に限りがあるので、1回に count か所まで）
    static func resolve(_ points: [GeoPoint], count: Int = 20) async {
        var attempted = Set<String>()
        var changed = false
        for p in points {
            guard attempted.count < count, !Task.isCancelled else { break }
            guard let key = key(for: p), names[key] == nil, attempted.insert(key).inserted else { continue }
            if let name = await lookUp(CLLocation(latitude: p.latitude, longitude: p.longitude)) {
                names[key] = name
                changed = true
            }
        }
        if changed { save() }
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
    private struct Row: Sendable {
        let id: UUID
        let date: Date
        let entity: PlayedSongEntity
        let point: GeoPoint?

        init(_ play: TrackPlayRecord, routePoints: inout SpotlightRoutePoints, revalidate: Bool = false) {
            id = play.playID
            date = play.observedAt
            entity = PlayedSongEntity(play: play, place: nil)
            let revision = play.spotlightRouteRevision
            if !revalidate, let cached = routePoints.matching(id, revision: revision) {
                point = cached.point
            } else {
                point = routePoints.point(for: id, data: play.routeData, revision: revision)
            }
        }
    }

    private struct ReadResult: Sendable {
        let rows: [Row]
        let window: [UUID: Date]
        let removed: Set<UUID>
    }

    private nonisolated static let limit = 500
    private static let removalsKey = "spotlightPendingPlayRemovals"
    private static var task: Task<Void, Never>?
    private enum Rebuild: Sendable { case launch, revalidate }
    private static var pendingRebuild: Rebuild?
    private static var recoveryAcknowledgements: [() -> Void] = []
    private static var changedIDs = Set<UUID>()
    private static var removedIDs = Set((UserDefaults.standard.stringArray(forKey: removalsKey) ?? []).compactMap(UUID.init(uuidString:)))
    private static var recent: [UUID: Date] = [:]
    private static var indexedContent = SpotlightIndexState()
    private static var indexedToken: Data?
    private static var indexedPeriod: Int?
    private static var unresolvedPlaces: [UUID: GeoPoint] = [:]
    private static var routePoints: SpotlightRoutePoints?
    private static var placeTask: Task<Void, Never>?
    private static var needsPlaceSweep = false
    private static let recovery = IndexRecovery()
    private static let index: CSSearchableIndex = {
        let index = CSSearchableIndex(name: "strolly-recorded-songs")
        index.indexDelegate = recovery
        return index
    }()

    private final class IndexRecovery: NSObject, CSSearchableIndexDelegate {
        func searchableIndex(_ searchableIndex: CSSearchableIndex,
                             reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
            Task { @MainActor in SpotlightIndexer.recover(acknowledgementHandler) }
        }

        func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String],
                             acknowledgementHandler: @escaping () -> Void) {
            Task { @MainActor in SpotlightIndexer.recover(acknowledgementHandler) }
        }
    }

    private static func recover(_ acknowledge: @escaping () -> Void) {
        recoveryAcknowledgements.append(acknowledge)
        reindex()
    }

    static func reindex(onLaunch: Bool = false) {
        guard #available(iOS 18.0, *) else { return }
        if !onLaunch { pendingRebuild = .revalidate }
        else if pendingRebuild == nil { pendingRebuild = .launch }
        start()
    }

    static func refreshIfNeeded() {
        guard let indexedPeriod, indexedPeriod != SpotlightIndexState.refreshPeriod() else { return }
        reindex()
    }

    static func recordCompleted(_ id: UUID) {
        guard #available(iOS 18.0, *) else { return }
        changedIDs.insert(id)
        start()
    }

    static func recordsCompleted(_ ids: Set<UUID>) {
        guard #available(iOS 18.0, *), !ids.isEmpty else { return }
        changedIDs.formUnion(ids)
        start()
    }

    static func remove(_ ids: [UUID]) {
        guard #available(iOS 18.0, *), !ids.isEmpty else { return }
        removedIDs.formUnion(ids)
        saveRemovals()
        start()
    }

    private static func saveRemovals() {
        if removedIDs.isEmpty {
            UserDefaults.standard.removeObject(forKey: removalsKey)
        } else {
            UserDefaults.standard.set(removedIDs.map(\.uuidString), forKey: removalsKey)
        }
    }

    @available(iOS 18.0, *)
    private static func start() {
        guard let container = RecordStore.container else { return }
        guard task == nil else { return }
        // 最初の同期を待っている間も、OS の再登録要求を受け付ける。
        _ = index
        task = Task(priority: .utility) {
            defer { task = nil }
            var failures = 0
            while pendingRebuild != nil || !changedIDs.isEmpty || !removedIDs.isEmpty {
                try? await Task.sleep(for: .seconds(5))
                let period = SpotlightIndexState.refreshPeriod()
                let needsRefresh = indexedPeriod.map { $0 != period } ?? false
                let rebuild = pendingRebuild ?? (needsRefresh ? .revalidate : nil)
                let changed = changedIDs
                let removed = removedIDs
                let acknowledgements = recoveryAcknowledgements
                pendingRebuild = nil
                changedIDs.removeAll()
                recoveryAcknowledgements.removeAll()
                let deletions = RecordChanges.shared.deletions
                do {
                    try await synchronize(in: container, rebuild: rebuild, changed: changed, removed: removed,
                                          period: period, deletions: deletions)
                    for acknowledge in acknowledgements { acknowledge() }
                    failures = 0
                } catch {
                    pendingRebuild = .revalidate
                    changedIDs.formUnion(changed)
                    recoveryAcknowledgements.insert(contentsOf: acknowledgements, at: 0)
                    // OS 側のエラーは次の記録や起動でも再試行できる。失敗が続くときは起こし続けない。
                    failures += 1
                    if failures >= 2 { return }
                }
            }
        }
    }

    @available(iOS 18.0, *)
    private static func synchronize(in container: ModelContainer, rebuild: Rebuild?, changed: Set<UUID>,
                                    removed: Set<UUID>, period: Int, deletions: Int) async throws {
        let previous = recent
        let cachedPoints = routePoints
        let (batch, points) = try await Task.detached(priority: .utility) {
            let previousPoints = cachedPoints ?? SpotlightRoutePoints.load(in: container)
            var points = previousPoints
            let changes = try readChanges(in: container, previous: previous, rebuild: rebuild,
                                          changed: changed, removed: removed, routePoints: &points)
            points.retain(changes.window)
            if points != previousPoints { points.save(in: container) }
            return (changes, points)
        }.value
        guard deletions == RecordChanges.shared.deletions else { throw CancellationError() }
        routePoints = points
        var missing = rebuild != nil ? [:] : unresolvedPlaces.filter { batch.window[$0.key] != nil }
        var content = rebuild == nil ? indexedContent : SpotlightIndexState()
        var entities: [PlayedSongEntity] = []
        let locale = Locale.current
        let timeZone = TimeZone.current
        // 曲名で探せるよう先に載せ、住所の問い合わせで基本情報の登録を待たせない。
        for row in batch.rows {
            let entity = row.entity
            entity.place = PlaceNames.cached(at: row.point)
            missing[row.id] = entity.place == nil && row.point.flatMap(PlaceNames.key(for:)) != nil ? row.point : nil
            let song = SpotlightIndexState.Song(title: entity.title, artist: entity.artist, heardAt: entity.heardAt,
                                                place: entity.place, artworkURL: entity.artworkURL)
            let changed = try content.update(song, id: row.id, locale: locale, timeZone: timeZone)
            if rebuild != nil || changed { entities.append(entity) }
        }
        content.retain(batch.window)
        let token = content.token(period: period)
        let savedToken = rebuild == .launch ? try? await index.fetchLastClientState() : nil
        guard deletions == RecordChanges.shared.deletions else { throw CancellationError() }
        if savedToken == token { entities.removeAll() }
        var committedToken = rebuild == .launch ? savedToken : indexedToken
        if !entities.isEmpty || !batch.removed.isEmpty {
            try await write(entities, removing: batch.removed, token: token,
                            expected: rebuild == nil ? indexedToken : nil, deletions: deletions)
            committedToken = token
        }
        guard deletions == RecordChanges.shared.deletions else { throw CancellationError() }
        indexedContent = content
        indexedToken = committedToken
        indexedPeriod = period
        recent = batch.window
        unresolvedPlaces = missing
        if !removed.isEmpty {
            removedIDs.subtract(removed)
            saveRemovals()
        }

        resolvePlaces(preferring: batch.rows.compactMap { missing[$0.id] })
    }

    @available(iOS 18.0, *)
    private static func write(_ entities: [PlayedSongEntity], removing removed: Set<UUID>, token: Data,
                              expected: Data?, deletions: Int) async throws {
        index.beginBatch()
        do {
            if !removed.isEmpty {
                try await index.deleteAppEntities(identifiedBy: removed.map(\.uuidString), ofType: PlayedSongEntity.self)
            }
            guard deletions == RecordChanges.shared.deletions else { throw CancellationError() }
            if !entities.isEmpty {
                let expires = Date.now.addingTimeInterval(30 * 86_400)
                let items = entities.map { entity in
                    let item = CSSearchableItem(appEntity: entity)
                    item.expirationDate = expires
                    return item
                }
                try await index.indexSearchableItems(items)
            }
            guard deletions == RecordChanges.shared.deletions else { throw CancellationError() }
        } catch {
            // 中断した登録を次回の起動で完了済みと判断しない。
            try? await index.endBatch(withClientState: Data("strolly-incomplete".utf8))
            throw error
        }
        if let expected {
            try await index.endIndexBatch(expectedClientState: expected, newClientState: token)
        } else {
            try await index.endBatch(withClientState: token)
        }
    }

    @available(iOS 18.0, *)
    private static func resolvePlaces(preferring newPoints: [GeoPoint] = []) {
        guard !unresolvedPlaces.isEmpty else { return }
        if placeTask != nil {
            needsPlaceSweep = true
            return
        }
        let points = newPoints + Array(unresolvedPlaces.values)
        needsPlaceSweep = false
        // 地名が調べ終わるまでの間にも、新しい記録をSpotlightに載せられるようにする。
        placeTask = Task(priority: .utility) {
            await PlaceNames.resolve(points)
            placeTask = nil
            let resolved = unresolvedPlaces.compactMap { id, point in PlaceNames.cached(at: point) == nil ? nil : id }
            if !resolved.isEmpty {
                changedIDs.formUnion(resolved)
                start()
            } else if needsPlaceSweep {
                resolvePlaces()
            }
        }
    }

    private nonisolated static func readChanges(in container: ModelContainer, previous: [UUID: Date], rebuild: Rebuild?,
                                                changed: Set<UUID>, removed: Set<UUID>,
                                                routePoints: inout SpotlightRoutePoints) throws -> ReadResult {
        let context = ModelContext(container)
        let deleted = try confirmedRemovals(removed, in: context)
        let processed = TrackPlayStatus.processed.rawValue
        let sorted = [SortDescriptor(\TrackPlayRecord.observedAt, order: .reverse)]
        var newest = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed }, sortBy: sorted)
        newest.fetchLimit = limit
        if let rebuild {
            newest.propertiesToFetch = recordProperties
            var rows: [Row] = []
            try StoredRecordBatches.forEach(newest, in: context, batchSize: 64) { play in
                rows.append(Row(play, routePoints: &routePoints, revalidate: rebuild == .revalidate))
            }
            return ReadResult(rows: rows, window: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.date) }), removed: deleted)
        }

        // 最近分を削除したときだけ、次に新しい記録を位置データなしで拾う。
        if !deleted.isDisjoint(with: previous.keys) {
            newest.propertiesToFetch = [\.playID, \.observedAt]
            let records = try context.fetch(newest)
            let window = Dictionary(uniqueKeysWithValues: records.map { ($0.playID, $0.observedAt) })
            let ids = records.compactMap { previous[$0.playID] == nil || changed.contains($0.playID) ? $0.playID : nil }
            return ReadResult(rows: try readRows(ids: ids, in: context, routePoints: &routePoints), window: window, removed: deleted)
        }

        let rows = try readRows(ids: Array(changed), in: context, routePoints: &routePoints)
        var window = previous
        for row in rows { window[row.id] = row.date }
        if window.count > limit {
            let newest = window.sorted {
                $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value > $1.value
            }.prefix(limit)
            window = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        return ReadResult(rows: rows.filter { window[$0.id] != nil }, window: window, removed: deleted)
    }

    private nonisolated static func confirmedRemovals(_ requested: Set<UUID>, in context: ModelContext) throws -> Set<UUID> {
        let ids = Array(requested)
        var missing = requested
        for start in stride(from: 0, to: ids.count, by: 128) {
            let batch = Array(ids[start..<min(start + 128, ids.count)])
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { batch.contains($0.playID) })
            descriptor.propertiesToFetch = [\.playID]
            missing.subtract(try context.fetch(descriptor).map(\.playID))
        }
        return missing
    }

    private nonisolated static var recordProperties: [PartialKeyPath<TrackPlayRecord>] {
        [\.playID, \.title, \.artist, \.startedAt, \.observedAt, \.artworkURL,
         \.processedAt, \.roadMatchedAt, \.routeBoundsSource, \.routeData]
    }

    private nonisolated static func readRows(ids: [UUID], in context: ModelContext,
                                             routePoints: inout SpotlightRoutePoints) throws -> [Row] {
        let processed = TrackPlayStatus.processed.rawValue
        var rows: [Row] = []
        for start in stride(from: 0, to: ids.count, by: 128) {
            let batch = Array(ids[start..<min(start + 128, ids.count)])
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                $0.statusRaw == processed && batch.contains($0.playID)
            })
            descriptor.propertiesToFetch = recordProperties
            rows.append(contentsOf: try context.fetch(descriptor).map { Row($0, routePoints: &routePoints) })
        }
        return rows
    }
}

private extension TrackPlayRecord {
    var spotlightRouteRevision: Date? {
        let revision = routeBoundsRevision
        return routeBoundsSource == revision && revision != .distantPast ? revision : nil
    }
}
