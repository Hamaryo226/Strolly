import Foundation
import UIKit

/// 開発用: 記録の仕組みの出来事（記録を始めた・位置の取り方を切り替えた・iOS に眠らされていた など）を日ごとに残す。
/// 移動ログに入れて、位置や再生の記録が途切れた理由が分かるようにする（14日で消す。TestFlight のビルドでも書く）
@MainActor
enum AppEventLog {
    struct Event: Codable {
        let t: Date
        /// recordingStarted・recordingStopped・locating・woke・suspended・foreground・background
        let event: String
        /// その時のアプリの状態（active・inactive・background）
        let appState: String
        let detail: String?
    }

    static func record(_ event: String, _ detail: String? = nil) {
        let entry = Event(t: Date(), event: event, appState: appState, detail: detail)
        guard let url = fileURL(for: entry.t), let line = try? encoder.encode(entry) else { return }
        pruneOnce()
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line + Data("\n".utf8))
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (line + Data("\n".utf8)).write(to: url, options: .atomic)
        }
    }

    /// その日の出来事（古い順）
    static func events(on day: Date) -> [Event] {
        guard let url = fileURL(for: day), let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Event.self, from: Data($0)) }
    }

    private static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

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
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
