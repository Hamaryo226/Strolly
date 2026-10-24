import Foundation
import SoundWalkCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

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
    }

    enum BackupError: LocalizedError {
        case unreadable
        case newerVersion

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Footnote のバックアップのファイルではないか、壊れています。"
            case .newerVersion: return "新しい版の Footnote で作ったバックアップです。アプリを新しくしてから読み込んでください。"
            }
        }
    }

    static let fileExtension = "footnote"
    private static let magic = Data("FNBK".utf8)
    private static let version = 1

    // MARK: - 書き出す

    /// 全部の記録をファイルに書き出し、その場所（一時フォルダ）と中身の数を返す
    static func export(container: ModelContainer) async throws -> (url: URL, summary: Summary) {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            let sessions = try context.fetch(FetchDescriptor<RecordingSession>())
            let locations = try context.fetch(FetchDescriptor<LocationSample>())
            let snapshots = try context.fetch(FetchDescriptor<PlaybackSnapshotRecord>())
            let plays = try context.fetch(FetchDescriptor<TrackPlayRecord>())
            let file = File(version: version, createdAt: Date(),
                            sessions: sessions.map(File.Session.init),
                            locations: locations.map(File.Location.init),
                            snapshots: snapshots.map(File.Snapshot.init),
                            plays: plays.map(File.Play.init))
            let json = try JSONEncoder().encode(file)
            let compressed = try (json as NSData).compressed(using: .lzfse) as Data
            let day = Date().formatted(.iso8601.year().month().day().dateSeparator(.omitted))
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Footnote-backup-\(day).\(fileExtension)")
            try (magic + compressed).write(to: url, options: .atomic)
            let summary = Summary(plays: plays.count, sessions: sessions.count,
                                  locations: locations.count, snapshots: snapshots.count)
            return (url, summary)
        }.value
    }

    // MARK: - 読み戻す

    /// ファイルから記録を足す（今ある記録は消さない）
    static func restore(from url: URL, container: ModelContainer) async throws -> Summary {
        try await Task.detached(priority: .userInitiated) {
            // ファイルの App から選んだファイルは、読む間だけ使う許可を取る
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = try decode(Data(contentsOf: url))
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let summary = try merge(file, into: context)
            try context.save()
            return summary
        }.value
    }

    private static func decode(_ data: Data) throws -> File {
        let json: Data
        if data.starts(with: magic) {
            guard let raw = try? (data.dropFirst(magic.count) as NSData).decompressed(using: .lzfse) as Data
            else { throw BackupError.unreadable }
            json = raw
        } else {
            // 縮めていない JSON もそのまま読む
            json = data
        }
        guard let file = try? JSONDecoder().decode(File.self, from: json) else { throw BackupError.unreadable }
        guard file.version <= version else { throw BackupError.newerVersion }
        return file
    }

    private static func merge(_ file: File, into context: ModelContext) throws -> Summary {
        var summary = Summary()
        var sessions = Dictionary(try context.fetch(FetchDescriptor<RecordingSession>()).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let existingSessionIDs = Set(sessions.keys)
        for item in file.sessions where sessions[item.id] == nil {
            let session = RecordingSession(id: item.id, startedAt: item.startedAt)
            session.endedAt = item.endedAt
            context.insert(session)
            sessions[item.id] = session
            summary.sessions += 1
        }

        // 歩いた位置: 今ある記録1回分には、まだない時刻のものだけ足す
        let locationsBySession = Dictionary(grouping: file.locations, by: \.sessionID)
        for (sessionID, items) in locationsBySession {
            guard let session = sessions[sessionID] else { continue }
            var known = Set<Date>()
            if existingSessionIDs.contains(sessionID) {
                let id = sessionID
                known = Set(try context.fetch(FetchDescriptor<LocationSample>(predicate: #Predicate { $0.sessionID == id }))
                    .map(\.timestamp))
            }
            for item in items where !known.contains(item.timestamp) {
                let sample = LocationSample(sessionID: sessionID, timestamp: item.timestamp, latitude: item.latitude,
                                            longitude: item.longitude, horizontalAccuracy: item.horizontalAccuracy,
                                            speed: item.speed)
                context.insert(sample)
                sample.session = session
                summary.locations += 1
            }
        }

        // 読み取った再生状態: 同じく、まだない時刻のものだけ
        let snapshotsBySession = Dictionary(grouping: file.snapshots.filter { $0.sessionID != nil }, by: { $0.sessionID! })
        for (sessionID, items) in snapshotsBySession {
            guard let session = sessions[sessionID] else { continue }
            let known = existingSessionIDs.contains(sessionID) ? Set(session.snapshots.map(\.observedAt)) : []
            for item in items where !known.contains(item.observedAt) {
                let snapshot = PlaybackSnapshotRecord(observedAt: item.observedAt, contentKind: item.contentKind,
                                                      contentID: item.contentID, progressMs: item.progressMs,
                                                      isPlaying: item.isPlaying)
                context.insert(snapshot)
                snapshot.session = session
                summary.snapshots += 1
            }
        }

        // 曲: 同じ playID の曲は飛ばす
        let knownPlays = Set(try context.fetch(FetchDescriptor<TrackPlayRecord>()).map(\.playID))
        for item in file.plays {
            guard !knownPlays.contains(item.playID) else {
                summary.skippedPlays += 1
                continue
            }
            let play = item.makeRecord()
            context.insert(play)
            play.session = item.sessionID.flatMap { sessions[$0] }
            summary.plays += 1
        }
        return summary
    }

    // MARK: - ファイルの中身

    /// バックアップのファイルの中身（モデルのそれぞれの値をそのまま入れる）
    private struct File: Codable {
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
                sessionID = snapshot.session?.id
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
                sessionID = play.session?.id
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

            func makeRecord() -> TrackPlayRecord {
                let track = TrackInfo(id: trackID, title: title, artist: artist, album: album, durationMs: durationMs,
                                      artworkURL: artworkURL)
                let play = TrackPlayRecord(playID: playID, track: track, observedAt: observedAt)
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

        let version: Int
        let createdAt: Date
        let sessions: [Session]
        let locations: [Location]
        let snapshots: [Snapshot]
        let plays: [Play]
    }
}

/// 設定の「バックアップ」。全部の記録をファイルに書き出す・ファイルから読み戻す
struct RecordBackupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var modelContext
    @State private var isWorking = false
    @State private var exported: (url: URL, summary: RecordBackup.Summary)?
    @State private var showsImporter = false
    @State private var resultText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task { await export() }
                } label: {
                    SettingLabel("バックアップを作る", symbol: "externaldrive.badge.plus", tint: .blue)
                }
                .disabled(isWorking)
                if let exported {
                    ShareLink(item: exported.url) {
                        SettingLabel("ファイルに保存・送る", symbol: "square.and.arrow.up", tint: .green)
                    }
                    Text("曲 \(exported.summary.plays)件・記録 \(exported.summary.sessions)回・位置 \(exported.summary.locations)点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("書き出す")
            } footer: {
                Text("全部の記録（曲・歩いた道・位置）を1つのファイルにまとめます。「ファイル」アプリや iCloud Drive に保存しておくと、機種変更やアプリを入れ直したあとに戻せます。")
            }

            Section {
                Button {
                    showsImporter = true
                } label: {
                    SettingLabel("バックアップから戻す", symbol: "arrow.down.doc", tint: .orange)
                }
                .disabled(isWorking)
                if let resultText {
                    Text(resultText).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("読み戻す")
            } footer: {
                Text("ファイルの記録を足します。今ある記録は消したり書き換えたりしません。同じ曲の記録はすでにあれば飛ばします。")
            }

            if let errorText {
                Section {
                    Text(errorText).foregroundStyle(.red)
                }
            }
        }
        .overlay {
            if isWorking { ProgressView().controlSize(.large) }
        }
        .navigationTitle("バックアップ")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            Task { await restore(url) }
        }
    }

    private func export() async {
        isWorking = true
        errorText = nil
        defer { isWorking = false }
        do {
            exported = try await RecordBackup.export(container: modelContext.container)
        } catch {
            errorText = "書き出せませんでした: \(error.localizedDescription)"
        }
    }

    private func restore(_ url: URL) async {
        isWorking = true
        errorText = nil
        resultText = nil
        defer { isWorking = false }
        do {
            let summary = try await RecordBackup.restore(from: url, container: modelContext.container)
            resultText = "曲 \(summary.plays)件・記録 \(summary.sessions)回・位置 \(summary.locations)点を足しました"
                + (summary.skippedPlays > 0 ? "（すでにあった曲 \(summary.skippedPlays)件は飛ばしました）" : "")
            // 地図・ホーム・Spotlight・今日の足跡を読み直す。処理待ちの曲は次に起動したときに処理する
            RecordChanges.shared.changed()
            SpotlightIndexer.reindex()
            model.coordinator.reloadTodayTrail()
        } catch {
            errorText = "読み戻せませんでした: \(error.localizedDescription)"
        }
    }
}
