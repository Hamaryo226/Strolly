import Compression
import Darwin
import Foundation
import SoundWalkCore
import SwiftData

/// 記録のバックアップ。記録は端末の中にしかないので、機種変更やアプリの削除に備えて、全部を1つのファイルに書き出し・読み戻す。
///
/// - 書き出すもの: 記録1回分（`RecordingSession`）・歩いた位置・読み取った再生状態・曲（ルート・判定の結果も）。
///   あとで判定を改良したときに処理し直せるよう、生の記録もそのまま入れる
/// - ファイル: JSON を LZFSE で縮めたもの（先頭に `magic`）。拡張子は `.footnote`
/// - 読み戻すときは足すだけ（今ある記録は消さない・書き換えない）。同じ曲（playID）・同じ記録1回分（id）は飛ばし、
///   今ある記録1回分には、まだない時刻の位置と再生状態だけを足す
/// - 重いので、裏の `ModelContext` で行う
enum RecordBackup {
    struct Summary: Sendable {
        var plays = 0
        var skippedPlays = 0
        var sessions = 0
        var locations = 0
        var snapshots = 0
        var containsLegacyArtwork = false
        /// nil は、変更した曲を個別に通知できる件数を超えた場合。
        var restoredPlayIDs: Set<UUID>? = []
    }

    final class Export: Sendable {
        let url: URL
        let summary: Summary

        fileprivate init(url: URL, summary: Summary) {
            self.url = url
            self.summary = summary
        }

        deinit {
            let directory = url.deletingLastPathComponent()
            DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
        }

        /// 共有シートが閉じるまで、画面で保管する書き出しとは別にファイルを保持する。
        func makeShareFile() throws -> URL {
            try Task.checkCancellation()
            let directory = try RecordBackup.makeTemporaryDirectory()
            let share = directory.appendingPathComponent(url.lastPathComponent)
            do {
                do { try FileManager.default.linkItem(at: url, to: share) }
                catch { try FileManager.default.copyItem(at: url, to: share) }
                try Task.checkCancellation()
                return share
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }

    enum BackupError: LocalizedError {
        case unreadable
        case newerVersion

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Strolly のバックアップのファイルではないか、壊れています。"
            case .newerVersion: return "新しい版の Strolly で作ったバックアップです。アプリを新しくしてから読み込んでください。"
            }
        }
    }

    static let fileExtension = "footnote"
    private static let version = 1
    private static let lookupBatchSize = 128
    private static let restorer = Restorer()

    // MARK: - 書き出す

    /// 全部の記録をファイルに書き出し、その場所（一時フォルダ）と中身の数を返す
    static func export(container: ModelContainer) async throws -> Export {
        let worker = Task.detached(priority: .userInitiated) {
            try writeBackup(in: ModelContext(container))
        }
        let exported = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return exported
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Strolly-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private static func writeBackup(in context: ModelContext) throws -> Export {
        try Task.checkCancellation()
        let folder = try makeTemporaryDirectory()
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }
        let now = Date()
        let day = now.formatted(.iso8601.year().month().day().dateSeparator(.omitted))
        let url = folder.appendingPathComponent("Strolly-backup-\(day).\(fileExtension)")
        let temporary = folder.appendingPathComponent(".backup.tmp")
        try Data().write(to: temporary)

        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        try handle.write(contentsOf: RecordBackupArchive.magic)
        let filter = try OutputFilter(.compress, using: .lzfse) { chunk in
            if let chunk { try handle.write(contentsOf: chunk) }
        }
        let encoder = JSONEncoder()
        try filter.write(Data("{\"version\":\(version),\"createdAt\":".utf8))
        try filter.write(try encoder.encode(now))

        // 同じ JSON の配列を小さなまとまりで書き、圧縮後のデータもそのままファイルに送る。
        func writeRows<Model: PersistentModel, Row: Encodable>(_ key: String, row: (Model) -> Row) throws -> Int {
            try filter.write(Data(",\"\(key)\":[".utf8))
            var count = 0
            var batch: [Row] = []
            let batchSize = 64

            func flush() throws {
                guard !batch.isEmpty else { return }
                try Task.checkCancellation()
                if count != 0 { try filter.write(Data(",".utf8)) }
                let json = try encoder.encode(batch)
                try filter.write(json.dropFirst().dropLast())
                count += batch.count
                batch.removeAll(keepingCapacity: true)
            }

            try StoredRecordBatches.forEach(FetchDescriptor<Model>(), in: context, batchSize: 128) { record in
                batch.append(row(record))
                if batch.count == batchSize { try flush() }
            }
            try flush()
            try filter.write(Data("]".utf8))
            return count
        }

        var summary = Summary()
        summary.sessions = try writeRows("sessions", row: File.Session.init)
        summary.locations = try writeRows("locations", row: File.Location.init)
        summary.snapshots = try writeRows("snapshots", row: File.Snapshot.init)
        summary.plays = try writeRows("plays", row: File.Play.init)
        try filter.write(Data("}".utf8))
        try filter.finalize()
        try handle.close()
        try Task.checkCancellation()
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        finished = true
        return Export(url: url, summary: summary)
    }

    // MARK: - 読み戻す

    /// ファイルから記録を足す（今ある記録は消さない）
    static func restore(from url: URL, container: ModelContainer) async throws -> Summary {
        try await restorer.restore(from: url, container: container)
    }

    /// 重複の確認から保存まで、別の復元を挟まない。
    private actor Restorer {
        func restore(from url: URL, container: ModelContainer) throws -> Summary {
            // ファイルの App から選んだファイルは、読む間だけ使う許可を取る
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            let restored = try autoreleasepool { try decodeAndMerge(from: url, in: container) }
            try Task.checkCancellation()
            try LegacyArtworkRepair.saveRestore(restored.context, adding: restored.legacyArtwork)
            return restored.summary
        }
    }

    private static func decodeAndMerge(from url: URL, in container: ModelContainer) throws -> RestoreContents {
        let decoder = JSONDecoder()
        decoder.userInfo[RestoreContents.containerKey] = container
        do {
            return try RecordBackupArchive.withJSON(from: url) { json in
                try decoder.decode(RestoreContents.self, from: json)
            }
        } catch is DecodingError {
            throw BackupError.unreadable
        } catch is FilterError {
            throw BackupError.unreadable
        }
    }

    private struct RestoreContents: Decodable {
        static let containerKey = CodingUserInfoKey(rawValue: "SoundWalk.RecordBackup.container")!
        private enum Field: String, CodingKey { case version, createdAt, sessions, locations, snapshots, plays }

        let context: ModelContext
        let summary: Summary
        let legacyArtwork: [String: [UUID]]

        init(from decoder: Decoder) throws {
            guard let container = decoder.userInfo[Self.containerKey] as? ModelContainer else { throw BackupError.unreadable }
            let fields = try decoder.container(keyedBy: Field.self)
            guard try fields.decode(Int.self, forKey: .version) <= version else { throw BackupError.newerVersion }
            _ = try fields.decode(Date.self, forKey: .createdAt)
            let sessions = try fields.decode([File.Session].self, forKey: .sessions)
            let locations = try fields.decode([File.Location].self, forKey: .locations)
            let snapshots = try fields.decode([File.Snapshot].self, forKey: .snapshots)
            var plays = try fields.nestedUnkeyedContainer(forKey: .plays)
            let context = ModelContext(container)
            context.autosaveEnabled = false
            self.context = context
            let merged = try merge(sessions: sessions, locations: locations, snapshots: snapshots, plays: &plays, into: context)
            summary = merged.summary
            legacyArtwork = merged.legacyArtwork
        }
    }

    private static func merge(sessions fileSessions: [File.Session], locations: [File.Location], snapshots: [File.Snapshot],
                              plays: inout any UnkeyedDecodingContainer, into context: ModelContext) throws
        -> (summary: Summary, legacyArtwork: [String: [UUID]]) {
        var summary = Summary()
        // 書き込み途中のオブジェクトを照合のたびに調べないよう、保存済みの値を読むコンテキストを分ける。
        let reader = ModelContext(context.container)
        var checkedSessions = Set(fileSessions.lazy.map(\.id))
        checkedSessions.formUnion(locations.lazy.map(\.sessionID))
        checkedSessions.formUnion(snapshots.lazy.compactMap(\.sessionID))
        let existingSessionIDs = try findSessions(checkedSessions, in: reader)
        var sessions = existingSessionIDs
        for item in fileSessions where sessions.insert(item.id).inserted {
            try Task.checkCancellation()
            let session = RecordingSession(id: item.id, startedAt: item.startedAt)
            session.endedAt = item.endedAt
            context.insert(session)
            summary.sessions += 1
        }

        // 歩いた位置: 今ある記録1回分には、まだない時刻のものだけ足す
        let locationsBySession = Dictionary(grouping: locations.indices) { locations[$0].sessionID }
        for (sessionID, indices) in locationsBySession {
            try Task.checkCancellation()
            guard sessions.contains(sessionID) else { continue }
            var known = Set<Date>()
            if existingSessionIDs.contains(sessionID) {
                let id = sessionID
                let dates = Set(indices.lazy.map { locations[$0].timestamp })
                known = try existingDates(dates, at: \LocationSample.timestamp, in: reader,
                    range: { first, last in #Predicate { $0.sessionID == id && $0.timestamp >= first && $0.timestamp <= last } },
                    exact: { dates in #Predicate { $0.sessionID == id && dates.contains($0.timestamp) } })
            }
            for index in indices {
                try Task.checkCancellation()
                let item = locations[index]
                guard known.insert(item.timestamp).inserted else { continue }
                let sample = LocationSample(sessionID: sessionID, timestamp: item.timestamp, latitude: item.latitude,
                                            longitude: item.longitude, horizontalAccuracy: item.horizontalAccuracy,
                                            speed: item.speed)
                context.insert(sample)
                summary.locations += 1
            }
        }

        // 読み取った再生状態: 同じく、まだない時刻のものだけ
        let snapshotsBySession = Dictionary(grouping: snapshots.indices) { snapshots[$0].sessionID }
        for (sessionID, indices) in snapshotsBySession {
            try Task.checkCancellation()
            guard let sessionID, sessions.contains(sessionID) else { continue }
            var known = Set<Date>()
            if existingSessionIDs.contains(sessionID) {
                let id = sessionID
                let dates = Set(indices.lazy.map { snapshots[$0].observedAt })
                known = try existingDates(dates, at: \PlaybackSnapshotRecord.observedAt, in: reader,
                    range: { first, last in #Predicate { $0.sessionID == id && $0.observedAt >= first && $0.observedAt <= last } },
                    exact: { times in #Predicate { $0.sessionID == id && times.contains($0.observedAt) } })
                if known.count < dates.count {
                    let legacy = try existingDates(dates.subtracting(known), at: \PlaybackSnapshotRecord.observedAt, in: reader,
                        range: { first, last in #Predicate { $0.sessionID == nil && $0.session?.id == id && $0.observedAt >= first && $0.observedAt <= last } },
                        exact: { times in #Predicate { $0.sessionID == nil && $0.session?.id == id && times.contains($0.observedAt) } })
                    known.formUnion(legacy)
                }
            }
            for index in indices {
                try Task.checkCancellation()
                let item = snapshots[index]
                guard known.insert(item.observedAt).inserted else { continue }
                let snapshot = PlaybackSnapshotRecord(sessionID: sessionID, observedAt: item.observedAt, contentKind: item.contentKind,
                                                      contentID: item.contentID, progressMs: item.progressMs,
                                                      isPlaying: item.isPlaying)
                context.insert(snapshot)
                summary.snapshots += 1
            }
        }

        // 曲: ファイルにあるIDだけを照合し、ファイル内で重複していた場合も最初の1件だけを足す。
        var legacyArtwork: [String: [UUID]] = [:]
        var inserted = Set<UUID>()
        var existingPlay = FetchDescriptor<TrackPlayRecord>()
        existingPlay.fetchLimit = 1
        let checksExistingPlays = try !plays.isAtEnd && reader.fetchCount(existingPlay) > 0
        while !plays.isAtEnd {
            try autoreleasepool {
                // 展開したルートなどを全曲分保持せず、保存待ちのモデルに移す。
                var batch: [File.Play] = []
                batch.reserveCapacity(lookupBatchSize)
                while batch.count < lookupBatchSize, !plays.isAtEnd {
                    try Task.checkCancellation()
                    batch.append(try plays.decode(File.Play.self))
                }

                let pendingSessions = Set(batch.compactMap(\.sessionID)).subtracting(checkedSessions)
                sessions.formUnion(try findSessions(pendingSessions, in: reader))
                checkedSessions.formUnion(pendingSessions)
                let known: Set<UUID>
                if checksExistingPlays {
                    let ids = batch.map(\.playID)
                    var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { ids.contains($0.playID) })
                    descriptor.propertiesToFetch = [\.playID]
                    known = Set(try reader.fetch(descriptor).lazy.map(\.playID))
                } else {
                    known = []
                }
                for item in batch {
                    try Task.checkCancellation()
                    guard !known.contains(item.playID), inserted.insert(item.playID).inserted else {
                        summary.skippedPlays += 1
                        continue
                    }
                    let sessionID = item.sessionID.flatMap { sessions.contains($0) ? $0 : nil }
                    context.insert(item.makeRecord(sessionID: sessionID))
                    summary.plays += 1
                    if LegacyArtworkRepair.needsRepair(item.artworkURL), MusicLinks.isCatalogID(item.trackID) {
                        legacyArtwork[item.trackID, default: []].append(item.playID)
                    }
                }
            }
        }
        summary.containsLegacyArtwork = !legacyArtwork.isEmpty
        summary.restoredPlayIDs = inserted.count <= RecordChanges.mapPlayLimit ? inserted : nil
        return (summary, legacyArtwork)
    }

    private static func findSessions(_ requested: Set<UUID>, in context: ModelContext) throws -> Set<UUID> {
        let ids = Array(requested)
        var sessions = Set<UUID>()
        for start in stride(from: 0, to: ids.count, by: lookupBatchSize) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + lookupBatchSize, ids.count)])
            var descriptor = FetchDescriptor<RecordingSession>(predicate: #Predicate { batch.contains($0.id) })
            descriptor.propertiesToFetch = [\.id]
            for session in try context.fetch(descriptor) { sessions.insert(session.id) }
        }
        return sessions
    }

    private static func existingDates<Row: PersistentModel>(_ requested: Set<Date>, at date: KeyPath<Row, Date>,
                                                            in context: ModelContext,
                                                            range: (Date, Date) -> Predicate<Row>,
                                                            exact: ([Date]) -> Predicate<Row>) throws -> Set<Date> {
        guard !requested.isEmpty else { return [] }
        let exactBatchSize = 512
        var found = Set<Date>()

        func collect(_ query: FetchDescriptor<Row>) throws {
            try Task.checkCancellation()
            try autoreleasepool {
                var descriptor = query
                descriptor.propertiesToFetch = [date]
                descriptor.includePendingChanges = false
                for (offset, row) in try context.fetch(descriptor).enumerated() {
                    if offset.isMultiple(of: lookupBatchSize) { try Task.checkCancellation() }
                    let value = row[keyPath: date]
                    if requested.contains(value) { found.insert(value) }
                }
            }
        }

        func collectExact(_ dates: ArraySlice<Date>) throws {
            for start in stride(from: dates.startIndex, to: dates.endIndex, by: exactBatchSize) {
                let batch = Array(dates[start..<min(start + exactBatchSize, dates.endIndex)])
                try collect(FetchDescriptor(predicate: exact(batch)))
            }
        }

        if requested.count <= exactBatchSize {
            try collect(FetchDescriptor(predicate: exact(Array(requested))))
            return found
        }
        guard #available(iOS 18, macOS 15, *) else {
            // 複合索引のないOSでも、照合対象が少なければ日時を絞って読み込む。
            // 時刻が多数ある場合は全表走査を繰り返さず、該当範囲のモデルを小分けに取得する。
            if requested.count <= 4 * exactBatchSize {
                try collectExact(Array(requested)[...])
            } else if let first = requested.min(), let last = requested.max() {
                var descriptor = FetchDescriptor(predicate: range(first, last))
                descriptor.propertiesToFetch = [date]
                try StoredRecordBatches.forEach(descriptor, in: context, batchSize: exactBatchSize) { row in
                    let value = row[keyPath: date]
                    if requested.contains(value) { found.insert(value) }
                }
            }
            return found
        }

        let dates = requested.sorted()
        let rangeBatchSize = 4_096
        for start in stride(from: 0, to: dates.count, by: rangeBatchSize) {
            try Task.checkCancellation()
            let end = min(start + rangeBatchSize, dates.count)
            var descriptor = FetchDescriptor(predicate: range(dates[start], dates[end - 1]))
            descriptor.includePendingChanges = false
            // 日時が密な範囲は索引でまとめて取得し、まばらな範囲は照合対象の日時だけを取得する。
            let count = try context.fetchCount(descriptor)
            guard count > 0 else { continue }
            if count <= (end - start) * 2 {
                try collect(descriptor)
            } else {
                try collectExact(dates[start..<end])
            }
        }
        return found
    }

    // MARK: - ファイルの中身

    /// バックアップのファイルの中身（モデルのそれぞれの値をそのまま入れる）
    private enum File {
        struct Session: Codable {
            let id: UUID
            let startedAt: Date
            let endedAt: Date?

            init(_ session: RecordingSession) {
                id = session.id
                startedAt = session.startedAt
                endedAt = session.endedAt
            }
        }

        struct Location: Codable {
            let sessionID: UUID
            let timestamp: Date
            let latitude: Double
            let longitude: Double
            let horizontalAccuracy: Double
            let speed: Double

            init(_ sample: LocationSample) {
                sessionID = sample.sessionID
                timestamp = sample.timestamp
                latitude = sample.latitude
                longitude = sample.longitude
                horizontalAccuracy = sample.horizontalAccuracy
                speed = sample.speed
            }
        }

        struct Snapshot: Codable {
            let sessionID: UUID?
            let observedAt: Date
            let contentKind: String
            let contentID: String?
            let progressMs: Int
            let isPlaying: Bool

            init(_ snapshot: PlaybackSnapshotRecord) {
                sessionID = snapshot.owningSessionID
                observedAt = snapshot.observedAt
                contentKind = snapshot.contentKind
                contentID = snapshot.contentID
                progressMs = snapshot.progressMs
                isPlaying = snapshot.isPlaying
            }
        }

        struct Play: Codable {
            let playID: UUID
            let sessionID: UUID?
            let trackID: String
            let title: String
            let artist: String
            let album: String?
            let durationMs: Int
            let artworkURL: URL?
            let sourceRaw: String
            let statusRaw: String
            let discardReasonRaw: String?
            let observedAt: Date
            let startedAt: Date?
            let endedAt: Date?
            let runsData: Data?
            let isEstimated: Bool
            let isRecovered: Bool
            let railStretchCount: Int
            let railChecked: Bool
            let routeData: Data?
            let distanceMeters: Double?
            let processedAt: Date?
            let failureReason: String?
            let rawRouteData: Data?
            let roadMatchRaw: String?
            let roadMatchedAt: Date?
            let motionData: Data?

            init(_ play: TrackPlayRecord) {
                playID = play.playID
                sessionID = play.owningSessionID
                trackID = play.trackID
                title = play.title
                artist = play.artist
                album = play.album
                durationMs = play.durationMs
                artworkURL = play.artworkURL
                sourceRaw = play.sourceRaw
                statusRaw = play.statusRaw
                discardReasonRaw = play.discardReasonRaw
                observedAt = play.observedAt
                startedAt = play.startedAt
                endedAt = play.endedAt
                runsData = play.runsData
                isEstimated = play.isEstimated
                isRecovered = play.isRecovered
                railStretchCount = play.railStretchCount
                railChecked = play.railChecked
                routeData = play.routeData
                distanceMeters = play.distanceMeters
                processedAt = play.processedAt
                failureReason = play.failureReason
                rawRouteData = play.rawRouteData
                roadMatchRaw = play.roadMatchRaw
                roadMatchedAt = play.roadMatchedAt
                motionData = play.motionData
            }

            func makeRecord(sessionID: UUID?) -> TrackPlayRecord {
                let track = TrackInfo(id: trackID, title: title, artist: artist, album: album, durationMs: durationMs,
                                      artworkURL: artworkURL)
                let play = TrackPlayRecord(playID: playID, track: track, observedAt: observedAt, sessionID: sessionID)
                play.sourceRaw = sourceRaw
                play.statusRaw = statusRaw
                play.discardReasonRaw = discardReasonRaw
                play.startedAt = startedAt
                play.endedAt = endedAt
                play.runsData = runsData
                play.isEstimated = isEstimated
                play.isRecovered = isRecovered
                play.railStretchCount = railStretchCount
                play.railChecked = railChecked
                play.routeData = routeData
                play.distanceMeters = distanceMeters
                play.processedAt = processedAt
                play.failureReason = failureReason
                play.rawRouteData = rawRouteData
                play.roadMatchRaw = roadMatchRaw
                play.roadMatchedAt = roadMatchedAt
                play.motionData = motionData
                return play
            }
        }
    }
}
