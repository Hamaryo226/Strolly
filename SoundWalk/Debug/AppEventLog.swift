import Foundation
import UIKit

/// 開発用: 記録の仕組みの出来事（記録を始めた・位置の取り方を切り替えた・iOS に眠らされていた など）を日ごとに残す。
/// 移動ログに入れて、位置や再生の記録が途切れた理由が分かるようにする（14日で消す。TestFlight のビルドでも書く）
enum AppEventLog {
    struct Event: Codable, Sendable {
        let t: Date
        /// recordingStarted・recordingStopped・locating・woke・suspended・foreground・background
        let event: String
        /// その時のアプリの状態（active・inactive・background）
        let appState: String
        let detail: String?
    }

    @MainActor
    static func record(_ event: String, _ detail: String? = nil) {
        let entry = Event(t: Date(), event: event, appState: appState, detail: detail)
        queue.async { append(entry) }
    }

    /// 裏へ回った時点のログを保存するまで、iOSに実行時間を確保してもらう。
    @MainActor
    static func enteringBackground() {
        let write = BackgroundWrite()
        record("background")
        guard let write else { return }
        Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                queue.async { continuation.resume() }
            }
            write.finish()
        }
    }

    @MainActor
    private final class BackgroundWrite {
        private var identifier: UIBackgroundTaskIdentifier = .invalid

        init?() {
            identifier = UIApplication.shared.beginBackgroundTask(withName: "SaveAppEvents") { [weak self] in
                self?.finish()
            }
            guard identifier != .invalid else { return nil }
        }

        func finish() {
            guard identifier != .invalid else { return }
            let finished = identifier
            identifier = .invalid
            UIApplication.shared.endBackgroundTask(finished)
        }
    }

    /// iOSから終了通知が来た場合は、それまでの記録をファイルに残す。
    @MainActor
    static func finishPendingWrites() {
        queue.sync {}
    }

    private static let queue = DispatchQueue(label: "com.soundwalk.app-events", qos: .utility)

    private static func append(_ entry: Event) {
        guard let url = fileURL(for: entry.t), var line = try? encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        pruneOnce()
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            if (try? handle.seekToEnd()) != nil { try? handle.write(contentsOf: line) }
        } else if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? line.write(to: url, options: .atomic)
        }
    }

    /// その日の出来事（古い順）
    static func events(on day: Date) async -> [Event] {
        let data: Data? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: fileURL(for: day).flatMap { try? Data(contentsOf: $0) })
            }
        }
        guard let data else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Event.self, from: $0) }
    }

    @MainActor
    private static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    // ファイル・整形・世代管理には保存キューからだけ触れる。
    private static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("AppEvents", isDirectory: true)

    private static func fileURL(for date: Date) -> URL? {
        directory?.appendingPathComponent("\(dayFormatter.string(from: date)).jsonl")
    }

    private static var pruned = false
    private static func pruneOnce() {
        guard !pruned, let directory else { return }
        pruned = true
        let limit = Date().addingTimeInterval(-14 * 24 * 3600)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < limit { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
