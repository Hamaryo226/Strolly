import CoreMotion
import Foundation
import SoundWalkCore
import SwiftData
import SwiftUI

/// 開発用: 1日分の移動の記録を、不具合を調べるための1つの JSON ファイルに書き出す（設定の「開発者向け」）。
///
/// 中身（時刻は ISO 8601。端末の時間帯も入れる）:
/// - 記録の回（起動ごと）・位置（緯度経度・精度・速さ）・再生状態の生の記録
/// - 曲ごとの再生（完走・捨てた理由・区間・道沿い補正の前後のルート・電車の区間・歩数と動き）
/// - その日の iPhone の動きの種類と、10分ごとの歩数（読めるときだけ）
/// - 記録の仕組みの出来事（記録を始めた・位置の取り方の切り替え・iOS に眠らされていた間。`AppEventLog`）
/// - 見立て（`MovementLogAnalysis`）: 1日の流れ・補正がおかしいかもしれない所・電車の見分けの理由を、
///   時刻と場所の名前付きで。どこがおかしかったかを言わなくても、ここから見当が付くようにする
///
/// 書き出したファイルは、アプリの「書類」の MovementLogs に残る（ファイルアプリの「この iPhone 内 > Footnote」や、
/// Mac の Finder から取り出せる）。共有ボタンで AirDrop・メールなどで送ることもできる
enum MovementLogExport {
    /// 記録がある日と、その日の件数
    struct Day: Identifiable, Hashable {
        var id: Date { start }
        let start: Date
        var locations = 0
        var plays = 0
    }

    /// 書き出す先（アプリの書類の中）
    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MovementLogs", isDirectory: true)
    }

    /// 記録がある日（新しい順）
    @MainActor
    static func days(context: ModelContext) -> [Day] {
        let calendar = Calendar.current
        var days: [Date: Day] = [:]
        var locations = FetchDescriptor<LocationSample>()
        locations.propertiesToFetch = [\.timestamp]
        for sample in (try? context.fetch(locations)) ?? [] {
            let day = calendar.startOfDay(for: sample.timestamp)
            days[day, default: Day(start: day)].locations += 1
        }
        var plays = FetchDescriptor<TrackPlayRecord>()
        plays.propertiesToFetch = [\.observedAt]
        for play in (try? context.fetch(plays)) ?? [] {
            let day = calendar.startOfDay(for: play.observedAt)
            days[day, default: Day(start: day)].plays += 1
        }
        return days.values.sorted { $0.start > $1.start }
    }

    /// 書き出したファイルの名前（例: SoundWalk-log-2026-10-22.json）
    static func fileName(for day: Date) -> String {
        "Footnote-log-\(dayString(day)).json"
    }

    /// その日の分を書き出して、ファイルの場所を返す
    @MainActor
    static func export(day: Date, context: ModelContext) async throws -> URL {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(24 * 3600)

        let locations = try context.fetch(FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= start && $0.timestamp < end }, sortBy: [SortDescriptor(\.timestamp)]))
        let snapshots = try context.fetch(FetchDescriptor<PlaybackSnapshotRecord>(
            predicate: #Predicate { $0.observedAt >= start && $0.observedAt < end }, sortBy: [SortDescriptor(\.observedAt)]))
        let plays = try context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.observedAt >= start && $0.observedAt < end }, sortBy: [SortDescriptor(\.observedAt)]))
        let sessions = try context.fetch(FetchDescriptor<RecordingSession>(sortBy: [SortDescriptor(\.startedAt)]))
            .filter { $0.startedAt < end && ($0.endedAt ?? .distantFuture) >= start }

        let dayMotion = await dayMotion(from: start, to: min(end, Date()))
        let events = AppEventLog.events(on: start)
        let analysis = await MovementLogAnalysis.analyze(
            points: locations.map(\.timedCoordinate),
            plays: plays.map { play in
                let begin = play.startedAt ?? play.observedAt
                return MovementLogAnalysis.PlayInfo(
                    playID: play.playID, title: "\(play.title) / \(play.artist)", status: play.statusRaw,
                    failureReason: play.failureReason, discardReason: play.discardReasonRaw,
                    roadMatch: play.roadMatchRaw, start: begin,
                    end: play.endedAt ?? begin.addingTimeInterval(Double(play.durationMs) / 1000),
                    route: play.route, rawRoute: play.rawRoute)
            },
            snapshots: snapshots.map { .init(time: $0.observedAt, isPlaying: $0.isPlaying && $0.contentID != nil) },
            events: events,
            motion: dayMotion?.timeline)

        let info = Bundle.main.infoDictionary
        let log = Log(
            app: .init(version: info?["CFBundleShortVersionString"] as? String,
                       build: info?["CFBundleVersion"] as? String,
                       generatedAt: Date(),
                       timeZone: TimeZone.current.identifier),
            analysis: analysis,
            day: dayString(start), start: start, end: end,
            counts: .init(locations: locations.count, snapshots: snapshots.count, plays: plays.count,
                          processed: plays.filter { $0.status == .processed }.count),
            sessions: sessions.map { .init(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt) },
            locations: locations.map {
                .init(t: $0.timestamp, lat: $0.latitude, lon: $0.longitude, accuracy: $0.horizontalAccuracy,
                      speed: $0.speed, session: $0.sessionID)
            },
            snapshots: snapshots.map {
                .init(t: $0.observedAt, kind: $0.contentKind, contentID: $0.contentID, progressMs: $0.progressMs,
                      isPlaying: $0.isPlaying)
            },
            plays: plays.map(Play.init),
            events: events,
            motion: dayMotion)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(timestamp.string(from: date))
        }
        let data = try encoder.encode(log)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(for: start))
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 形

    private struct Log: Encodable {
        struct App: Encodable {
            let version: String?
            let build: String?
            let generatedAt: Date
            let timeZone: String
        }

        struct Counts: Encodable {
            let locations: Int
            let snapshots: Int
            let plays: Int
            let processed: Int
        }

        struct Session: Encodable {
            let id: UUID
            let startedAt: Date
            let endedAt: Date?
        }

        struct Location: Encodable {
            let t: Date
            let lat: Double
            let lon: Double
            let accuracy: Double
            let speed: Double
            let session: UUID
        }

        struct Snapshot: Encodable {
            let t: Date
            let kind: String
            let contentID: String?
            let progressMs: Int
            let isPlaying: Bool
        }

        let app: App
        let analysis: MovementLogAnalysis.Analysis
        let day: String
        let start: Date
        let end: Date
        let counts: Counts
        let sessions: [Session]
        let locations: [Location]
        let snapshots: [Snapshot]
        let plays: [Play]
        /// 記録の仕組みの出来事（`AppEventLog`）
        let events: [AppEventLog.Event]
        let motion: DayMotion?
    }

    /// 1回の再生（判定と処理の結果を全部）
    private struct Play: Encodable {
        let playID: UUID
        let trackID: String
        let title: String
        let artist: String
        let album: String?
        let durationMs: Int
        let source: String
        let status: String
        let discardReason: String?
        let failureReason: String?
        let observedAt: Date
        let startedAt: Date?
        let endedAt: Date?
        let processedAt: Date?
        let isEstimated: Bool
        let isRecovered: Bool
        let roadMatch: String?
        let railStretchCount: Int
        let distanceMeters: Double?
        let session: UUID?
        let runs: [PlayRun]
        let route: PlayRoute?
        let rawRoute: PlayRoute?
        let motion: MotionTimeline?

        init(_ play: TrackPlayRecord) {
            playID = play.playID
            trackID = play.trackID
            title = play.title
            artist = play.artist
            album = play.album
            durationMs = play.durationMs
            source = play.sourceRaw
            status = play.statusRaw
            discardReason = play.discardReasonRaw
            failureReason = play.failureReason
            observedAt = play.observedAt
            startedAt = play.startedAt
            endedAt = play.endedAt
            processedAt = play.processedAt
            isEstimated = play.isEstimated
            isRecovered = play.isRecovered
            roadMatch = play.roadMatchRaw
            railStretchCount = play.railStretchCount
            distanceMeters = play.distanceMeters
            session = play.session?.id
            runs = play.runs
            route = play.route
            rawRoute = play.rawRoute
            motion = play.motion
        }
    }

    /// その日の iPhone の動き（iPhone が残している7日分のうち）
    private struct DayMotion: Encodable {
        struct Activity: Encodable {
            let start: Date
            let kind: String
            let confidence: Int
            /// 電車の見分けに使う種類（書き出さない）
            let activity: MotionActivity

            enum CodingKeys: String, CodingKey { case start, kind, confidence }
        }

        struct Steps: Encodable {
            let start: Date
            let end: Date
            let steps: Int
            let distance: Double?
        }

        let activities: [Activity]
        /// 10分ごとの歩数
        let steps: [Steps]
        /// 見立てで電車を見分けるのに使う形（書き出さない）
        var timeline: MotionTimeline {
            MotionTimeline(steps: steps.map { StepBucket(start: $0.start, end: $0.end, steps: $0.steps, distance: $0.distance) },
                           activities: activities.map { ActivitySpan(start: $0.start, activity: $0.activity) },
                           end: steps.last?.end ?? activities.last?.start ?? Date())
        }

        enum CodingKeys: String, CodingKey { case activities, steps }
    }

    // MARK: - 動き

    private static func dayMotion(from start: Date, to end: Date) async -> DayMotion? {
        guard end > start, Date().timeIntervalSince(start) < MotionHistory.retention,
              CMPedometer.authorizationStatus() == .authorized else { return nil }
        async let activities = activities(from: start, to: end)
        async let steps = steps(from: start, to: end)
        let motion = DayMotion(activities: await activities, steps: await steps)
        return motion.activities.isEmpty && motion.steps.isEmpty ? nil : motion
    }

    private static func activities(from start: Date, to end: Date) async -> [DayMotion.Activity] {
        guard CMMotionActivityManager.isActivityAvailable() else { return [] }
        let manager = CMMotionActivityManager()
        let found: [CMMotionActivity] = await withCheckedContinuation { continuation in
            manager.queryActivityStarting(from: start, to: end, to: .main) { activities, _ in
                continuation.resume(returning: activities ?? [])
            }
        }
        return found.map { activity in
            let kinds = [(activity.walking, "walking"), (activity.running, "running"), (activity.cycling, "cycling"),
                         (activity.automotive, "automotive"), (activity.stationary, "stationary"),
                         (activity.unknown, "unknown")].filter(\.0).map(\.1)
            let main: MotionActivity = activity.confidence == .low ? .unknown
                : activity.automotive ? .automotive : activity.cycling ? .cycling : activity.running ? .running
                : activity.walking ? .walking : activity.stationary ? .stationary : .unknown
            return .init(start: activity.startDate, kind: kinds.isEmpty ? "none" : kinds.joined(separator: "+"),
                         confidence: activity.confidence.rawValue, activity: main)
        }
    }

    private static func steps(from start: Date, to end: Date) async -> [DayMotion.Steps] {
        guard CMPedometer.isStepCountingAvailable() else { return [] }
        let pedometer = CMPedometer()
        var result: [DayMotion.Steps] = []
        var from = start
        while from < end {
            let to = min(from.addingTimeInterval(10 * 60), end)
            let data: CMPedometerData? = await withCheckedContinuation { continuation in
                pedometer.queryPedometerData(from: from, to: to) { data, _ in continuation.resume(returning: data) }
            }
            if let data, data.numberOfSteps.intValue > 0 {
                result.append(.init(start: from, end: to, steps: data.numberOfSteps.intValue,
                                    distance: data.distance?.doubleValue))
            }
            from = to
        }
        return result
    }

    // MARK: - 日付

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 端末の時間帯付きの ISO 8601（ミリ秒まで）
    private static let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()
}

/// 開発用: 移動ログを日付ごとに書き出すページ（設定の「開発者向け」から）
struct MovementLogExportView: View {
    @Environment(\.modelContext) private var context
    @State private var days: [MovementLogExport.Day]?
    /// 書き出したファイル（日ごと）
    @State private var files: [Date: URL] = [:]
    @State private var exporting: Date?
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if let days {
                    if days.isEmpty {
                        Text("まだ記録がありません").foregroundStyle(.secondary)
                    }
                    ForEach(days) { day in row(day) }
                } else {
                    ProgressView()
                }
            } footer: {
                Text("日付ごとに、位置・再生状態・曲ごとの判定とルート・その日の歩数と動きを1つのJSONファイルに書き出します。1日の流れと、補正がおかしいかもしれない所（時刻・場所の名前付き）も自動で書き込むので、どこがおかしかったかを伝えなくても大丈夫です（線路と場所の名前を調べるため、書き出すときに通信します）。ファイルはアプリの書類の「MovementLogs」に残り、ファイルアプリ（この iPhone 内 > Footnote）やMacのFinderから取り出せます。共有ボタンからAirDropなどで送ることもできます。")
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
        }
        .navigationTitle("移動ログの書き出し")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            days = MovementLogExport.days(context: context)
            // 前に書き出したファイルがあれば、そのまま送れるようにする
            for day in days ?? [] {
                let url = MovementLogExport.directory.appendingPathComponent(MovementLogExport.fileName(for: day.start))
                if FileManager.default.fileExists(atPath: url.path) { files[day.start] = url }
            }
        }
    }

    private func row(_ day: MovementLogExport.Day) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(day.start, format: .dateTime.year().month().day().weekday())
                Text("位置 \(day.locations)件・曲 \(day.plays)曲")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if exporting == day.start {
                ProgressView()
            } else {
                Button(files[day.start] == nil ? "書き出す" : "書き出し直す") { export(day.start) }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                if let url = files[day.start] {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("送る")
                }
            }
        }
    }

    private func export(_ day: Date) {
        guard exporting == nil else { return }
        exporting = day
        errorText = nil
        Task {
            defer { exporting = nil }
            do {
                files[day] = try await MovementLogExport.export(day: day, context: context)
            } catch {
                errorText = "書き出せませんでした（\(error.localizedDescription)）"
            }
        }
    }
}
