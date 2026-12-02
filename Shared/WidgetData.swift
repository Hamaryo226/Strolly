import AppIntents
import Foundation
import MusicKit

/// アプリとウィジェットで受け渡す、今日の様子（App Group の共有フォルダに JSON で置く）
struct WidgetData: Codable, Equatable, Sendable {
    var updatedAt: Date
    /// 今日記録した曲数・歩いた距離（m）
    var todaySongs: Int
    var todayMeters: Double
    /// 今の曲（なければ最後に聴いた曲）
    var title: String?
    var artist: String?
    var isPlaying: Bool
    /// ジャケットの画像のファイル名（共有フォルダの中）
    var artworkFile: String?

    static let appGroup = "group.com.ryotahamaguchi.soundwalk"
    static let kind = "FootnoteToday"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var placeholder: WidgetData {
        WidgetData(updatedAt: Date(), todaySongs: 6, todayMeters: 2400, title: "夜明けのプロムナード",
                   artist: "デモ・アーティスト", isPlaying: true, artworkFile: nil)
    }

    var distanceText: String { Self.distanceText(meters: todayMeters) }

    static func distanceText(meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return "0m" }
        return meters >= 1000 ? String(format: "%.1fkm", meters / 1000) : "\(Int(meters))m"
    }

    func hasSameSummary(as other: Self) -> Bool {
        todaySongs == other.todaySongs && (todayMeters == other.todayMeters || distanceText == other.distanceText)
    }

    func hasSamePlayback(as other: Self) -> Bool {
        title == other.title && artist == other.artist && isPlaying == other.isPlaying && artworkFile == other.artworkFile
    }

    static func load() -> WidgetData? {
        guard let url = folder?.appendingPathComponent("today.json"), let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetData.self, from: data)
    }

    func save() {
        guard let url = Self.folder?.appendingPathComponent("today.json") else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(self).write(to: url, options: .atomic)
    }

    /// 日付が変わっていれば、今日の数は 0
    var forToday: WidgetData {
        guard !Calendar.current.isDateInToday(updatedAt) else { return self }
        var copy = self
        copy.todaySongs = 0
        copy.todayMeters = 0
        return copy
    }
}

/// ウィジェットの再生・一時停止のボタン（アプリの中のプレイヤーを操作する。音の再生の意図なので、アプリの中で動く）
struct ToggleInAppPlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "再生・一時停止"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let player = ApplicationMusicPlayer.shared
        if player.state.playbackStatus == .playing {
            player.pause()
        } else if player.queue.currentEntry != nil {
            try await player.play()
        }
        return .result()
    }
}
