import Foundation
import MusicKit

/// ミュージックのタブで読んだ段（ホーム・新着・ラジオ・ライブラリ・ジャンル）を覚えておく。
/// 開いたときは覚えている分をすぐ出し、古ければ裏で読み直す（読み込み中の画面をなるべく出さない）。
/// ホームはアプリを閉じても残し、次に起動したときもすぐ出す。Apple Music を使えるようになったら、裏で先に読んでおく
@MainActor
final class MusicPageCache {
    static let shared = MusicPageCache()

    /// これより新しければ読み直さない
    static let freshFor: TimeInterval = 10 * 60
    static let homeKey = "home"

    private struct Entry {
        var sections: [MusicHomeSection]
        var loadedAt: Date
    }

    private var entries: [String: Entry] = [:]
    /// 読んでいる途中（先読みと、開いたときの読み込みを1回にまとめる）
    private var tasks: [String: Task<[MusicHomeSection], Error>] = [:]
    private var didWarmUp = false

    private init() {
        if let saved = Self.loadSavedHome() { entries[Self.homeKey] = saved }
    }

    /// 覚えている段（古くても返す）
    func sections(_ key: String) -> [MusicHomeSection]? {
        guard AppleMusicCatalog.isAuthorized else { return nil }
        return entries[key]?.sections
    }

    func isFresh(_ key: String) -> Bool {
        guard let entry = entries[key] else { return false }
        return Date().timeIntervalSince(entry.loadedAt) < Self.freshFor
    }

    /// 読む（読んでいる途中なら、それを待つ）。読めたら覚える
    func load(_ key: String, _ work: @escaping @MainActor () async throws -> [MusicHomeSection]) async throws -> [MusicHomeSection] {
        if let running = tasks[key] { return try await running.value }
        let task = Task { @MainActor in try await work() }
        tasks[key] = task
        defer { tasks[key] = nil }
        let sections = try await task.value
        entries[key] = Entry(sections: sections, loadedAt: Date())
        if key == Self.homeKey { Self.saveHome(entries[key]!) }
        MusicItemAction.prefetch(sections.flatMap { $0.items.prefix(3) })
        AppleMusicCatalog.shared.prefetchPlaylists(sections.flatMap { $0.items.prefix(2) }.filter { $0.kind == .playlist }.map(\.id))
        return sections
    }

    /// 古いか、まだ読んでいなければ読む
    func refreshIfStale(_ key: String, _ work: @escaping @MainActor () async throws -> [MusicHomeSection]) async throws -> [MusicHomeSection]? {
        guard !isFresh(key) else { return nil }
        return try await load(key, work)
    }

    /// 起動したとき（Apple Music を使えるようになったとき）に、ホーム・カテゴリー・新着・ラジオを裏で読んでおく。
    /// 起動の直後の処理と重ならないよう、少し待ってから
    func warmUp() {
        guard AppleMusicCatalog.isAuthorized, !didWarmUp else { return }
        didWarmUp = true
        Task(priority: .utility) { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            let catalog = AppleMusicCatalog.shared
            _ = try? await refreshIfStale(Self.homeKey) { try await catalog.homeSections() }
            _ = try? await catalog.genreTiles()
            for source in [MusicBrowseSource.newMusic, .radio] {
                _ = try? await refreshIfStale(source.id) { try await source.load() }
            }
        }
    }

    // MARK: - ホームを残す

    private struct SavedHome: Codable {
        var sections: [MusicHomeSection]
        var loadedAt: Date
    }

    private static var homeFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("music-home.json")
    }

    private static func loadSavedHome() -> Entry? {
        guard let file = homeFile, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(SavedHome.self, from: data) else { return nil }
        return Entry(sections: saved.sections, loadedAt: saved.loadedAt)
    }

    private static func saveHome(_ entry: Entry) {
        guard let file = homeFile else { return }
        let saved = SavedHome(sections: entry.sections, loadedAt: entry.loadedAt)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }
}
