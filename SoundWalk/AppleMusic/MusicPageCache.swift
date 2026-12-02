import Foundation
import MusicKit
import Observation

/// 「あなたに」は起動時に選曲し、アプリが動いている間は結果を共有する。
/// 新着・ラジオ・ライブラリ・ジャンルには個別の有効期限を使う。
@MainActor
@Observable
final class MusicPageCache {
    static let shared = MusicPageCache()

    enum HomeState {
        case waiting
        case loading
        case ready([MusicHomeSection])
        case failed(Error)
    }

    private(set) var home: HomeState = .waiting
    @ObservationIgnored private var homeSections: MusicRecentShelf?
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    @ObservationIgnored private var homeDeadline: Task<Void, Never>?
    @ObservationIgnored private var homeNeedsRetry = false

    private var hasHomeSections: Bool { homeSections?.hasSections == true }

    private struct HomeLoadTimeout: LocalizedError {
        var errorDescription: String? { "Apple Musicの応答がありませんでした。" }
    }

    /// これより新しければ読み直さない
    static let freshFor: TimeInterval = 10 * 60

    @Observable
    fileprivate final class Entry {
        var sections: [MusicHomeSection]?
        var libraryNeedsRetry = false
        @ObservationIgnored var loadedAt: Date?
        @ObservationIgnored var libraryFreshness = MusicLibraryShelfFreshness()
    }

    private struct BrowseLoad: Hashable, Sendable {
        let source: MusicBrowseSource
        let revision: UInt64?
    }

    @ObservationIgnored private let newMusic = Entry()
    @ObservationIgnored private let radio = Entry()
    @ObservationIgnored private let library = Entry()
    @ObservationIgnored private let genres = MusicDetailLoader<String, [MusicHomeSection]>(
        countLimit: 8, costLimit: 720, freshFor: .seconds(MusicPageCache.freshFor), keepsExpiredValues: true
    ) { $0.reduce(0) { $0 + $1.items.count } }
    @ObservationIgnored private let genreFiles = MusicGenreSessionCache(
        directory: URL.temporaryDirectory.appendingPathComponent("SoundWalkGenreCharts", isDirectory: true)
    )
    /// 読んでいる途中（先読みと、開いたときの読み込みを1回にまとめる）
    @ObservationIgnored private let browseRequests = SharedMusicRequests<BrowseLoad, [MusicHomeSection]>()
    @ObservationIgnored private var didWarmUp = false

    private init() {}

    /// 起動・復帰・音楽タブを開いたときに呼ぶ。結果と実行中の処理は画面を作り直しても使う。
    func prepareHome(retryIfUnavailable: Bool = false) {
        guard homeTask == nil else { return }
        switch home {
        case .waiting: break
        case .failed where retryIfUnavailable: break
        case .ready where retryIfUnavailable && homeNeedsRetry: break
        default: return
        }
        #if DEBUG
        let isDemo = MusicWorkspaceDemo.isEnabled
        #else
        let isDemo = false
        #endif
        guard isDemo || AppleMusicCatalog.isAuthorized else { return }
        if !isDemo { MusicRecentHistory.shared.prepareRecordedAlbums() }
        let file = Self.homeFile(isDemo: isDemo)
        let hasExistingSections = hasHomeSections
        if !hasExistingSections { home = .loading }
        homeTask = Task(priority: .userInitiated) {
            if !hasExistingSections, let file, let saved = await Self.loadSavedHome(from: file) {
                guard !Task.isCancelled else { return }
                showHome(saved.sections)
            }
            guard !Task.isCancelled else { return }
            let showsPreviousHome = hasHomeSections
            let showAvailable: ([MusicHomeSection], Bool) -> Void = { sections, recommendationsReady in
                // 保存分を表示中は、新しい選曲が読めるまで棚を残す。
                guard !Task.isCancelled, !showsPreviousHome || recommendationsReady else { return }
                self.showHome(sections)
            }
            do {
                let sections: [MusicHomeSection]
                #if DEBUG
                if isDemo {
                    sections = try await MusicWorkspaceDemo.loadHome(onAvailable: showAvailable)
                } else {
                    sections = try await AppleMusicCatalog.shared.homeSections(onAvailable: showAvailable)
                }
                #else
                sections = try await AppleMusicCatalog.shared.homeSections(onAvailable: showAvailable)
                #endif
                finishHome(.success(sections), file: file, isDemo: isDemo)
            } catch {
                finishHome(.failure(error), file: file, isDemo: isDemo)
            }
        }
        // MusicKit が応答しないときも、読み込み表示を解除して他のカテゴリを使えるようにする。
        homeDeadline = Task {
            do { try await Task.sleep(for: .seconds(25)) }
            catch { return }
            finishHome(.failure(HomeLoadTimeout()), file: file, isDemo: isDemo, timedOut: true)
        }
    }

    private func finishHome(_ result: Result<[MusicHomeSection], Error>, file: URL?, isDemo: Bool, timedOut: Bool = false) {
        guard !Task.isCancelled else { return }

        // 先に終わった側だけが表示を更新する。取り消しの後で届いた応答は反映しない。
        if timedOut { homeTask?.cancel() }
        else { homeDeadline?.cancel() }
        homeTask = nil
        homeDeadline = nil
        homeNeedsRetry = true
        switch result {
        case .success(let sections) where !sections.isEmpty:
            showHome(sections)
            homeNeedsRetry = false
            if let file { Self.saveHome(sections, to: file) }
            if !isDemo { prefetch(sections) }
        case .success:
            if !hasHomeSections { showHome([]) }
        case .failure(let error):
            if !hasHomeSections { home = .failed(error) }
        }
    }

    private func showHome(_ sections: [MusicHomeSection]) {
        homeSections = MusicRecentShelf(sections)
        refreshHomeHistory()
    }

    /// 画面が描画されるたびに履歴を突き合わせず、取得結果か再生履歴が変わったときにだけまとめる。
    func refreshHomeHistory() {
        guard let homeSections else { return }
        let recent: [MusicRecentShelf.Item]
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { recent = MusicWorkspaceDemo.localHistory.map(MusicRecentShelf.Item.init) }
        else { recent = MusicRecentHistory.shared.localAlbums }
        #else
        recent = MusicRecentHistory.shared.localAlbums
        #endif
        let updated = homeSections.merging(recent, preferNew: true)
        if case .ready(let current) = home, current == updated { return }
        home = .ready(updated)
    }

    /// 覚えている段（古くても返す）
    func sections(_ source: MusicBrowseSource) -> [MusicHomeSection]? {
        guard canReadMusic else { return nil }
        return entry(for: source).sections
    }

    private var canReadMusic: Bool {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { return true }
        #endif
        return AppleMusicCatalog.isAuthorized
    }

    private func entry(for source: MusicBrowseSource) -> Entry {
        switch source {
        case .newMusic: newMusic
        case .radio: radio
        case .library: library
        }
    }

    func cachedGenreSections(id: String) -> [MusicHomeSection]? {
        guard canReadMusic else { return nil }
        return genres.cachedValue(for: id, includingExpired: true)
    }

    func genreSections(id: String, onPreview: ([MusicHomeSection]) -> Void) async throws -> [MusicHomeSection] {
        try Task.checkCancellation()
        guard canReadMusic else { throw AppleMusicError.notAuthorized }
        if let fresh = genres.cachedValue(for: id) { return fresh }
        if let stale = genres.cachedValue(for: id, includingExpired: true) {
            onPreview(stale)
        } else if let saved = await genreFiles.snapshot(for: id) {
            try Task.checkCancellation()
            if let remaining = saved.remainingFreshness(at: .now, freshFor: Self.freshFor) {
                return try await genres.value(for: id, remainingFreshness: remaining) { saved.sections }
            }
            onPreview(saved.sections)
        }

        return try await genres.value(for: id) { [self] in
            let snapshot = try await loadGenreSnapshot(id: id)
            try Task.checkCancellation()
            await genreFiles.store(snapshot, for: id)
            try Task.checkCancellation()
            prefetch(snapshot.sections)
            return snapshot.sections
        }
    }

    private func loadGenreSnapshot(id: String) async throws -> MusicGenreSessionCache.Snapshot {
        #if DEBUG
        if MusicWorkspaceDemo.profilesGenreCache {
            let sections = try await MusicWorkspaceDemo.loadGenreSections(id: id)
            return .init(sections: sections, loadedAt: MusicWorkspaceDemo.genreSnapshotDate(id: id))
        }
        #endif
        let sections = try await AppleMusicCatalog.shared.genreSections(id: id)
        return .init(sections: sections, loadedAt: .now)
    }

    func discardGenreCache() { genres.discardCachedValues() }

    func cancelLibraryLoad() {
        browseRequests.cancel { $0.source == .library }
    }

    func isFresh(_ source: MusicBrowseSource) -> Bool {
        let entry = entry(for: source)
        if let revision = libraryRevision(for: source) {
            return entry.libraryFreshness.pending(revision: revision, now: .now, freshFor: Self.freshFor).isEmpty
        }
        guard let loadedAt = entry.loadedAt else { return false }
        return Date().timeIntervalSince(loadedAt) < Self.freshFor
    }

    var libraryNeedsRetry: Bool { library.libraryNeedsRetry }

    private func libraryRevision(for source: MusicBrowseSource) -> UInt64? {
        source == .library ? MusicLibrarySync.shared.revision : nil
    }

    /// 読む（読んでいる途中なら、それを待つ）。読めたら覚える
    typealias Loader = @MainActor (_ onPreview: ([MusicHomeSection]) -> Void) async throws -> [MusicHomeSection]

    func load(_ source: MusicBrowseSource, using work: Loader? = nil) async throws -> [MusicHomeSection] {
        let currentLibraryRevision = MusicLibrarySync.shared.revision
        let revision = source == .library ? currentLibraryRevision : nil
        let load = BrowseLoad(source: source, revision: revision)
        let entry = entry(for: source)
        return try await browseRequests.value(for: load) { [self] in
            let publish: ([MusicHomeSection]) -> Void = { sections in
                guard !Task.isCancelled, revision == self.libraryRevision(for: source),
                      source == .library || (entry.sections == nil && !sections.isEmpty),
                      entry.sections != sections else { return }
                entry.sections = sections
            }
            let sections: [MusicHomeSection]
            if let work {
                sections = try await work(publish)
            } else {
                let catalog = AppleMusicCatalog.shared
                sections = switch source {
                case .newMusic: try await catalog.newMusicSections(onPreview: publish)
                case .radio: try await catalog.radioSections(onPreview: publish)
                case .library: try await loadLibrary(entry, revision: currentLibraryRevision, publish: publish)
                }
            }
            try Task.checkCancellation()
            guard revision == libraryRevision(for: source) else { throw CancellationError() }
            entry.loadedAt = Date()
            if work != nil, let revision {
                entry.libraryFreshness.didLoad(MusicLibraryShelf.allCases, revision: revision, at: .now)
                entry.libraryNeedsRetry = false
            }
            if entry.sections != sections { entry.sections = sections }
            prefetch(sections)
            return sections
        }
    }

    private func loadLibrary(_ entry: Entry, revision: UInt64, publish: ([MusicHomeSection]) -> Void) async throws -> [MusicHomeSection] {
        let pending = entry.libraryFreshness.pending(revision: revision, now: .now, freshFor: Self.freshFor)
        guard !pending.isEmpty else { return entry.sections ?? [] }
        var unanswered = Set(pending)
        do {
            let sections = try await AppleMusicCatalog.shared.librarySections(pending, previous: entry.sections ?? [], version: revision) { shelf, updated in
                unanswered.remove(shelf)
                let date = shelf == .playlists ? MusicLibrarySync.shared.playlistsLoadedAt(revision: revision) : nil
                entry.libraryFreshness.didLoad([shelf], revision: revision, at: date ?? .now)
                if !updated.isEmpty {
                    publish(updated)
                } else if entry.sections?.isEmpty == false {
                    // 最後の棚が消えたら古い内容を外し、空の確定は残りの応答を待つ。
                    entry.sections = nil
                }
            }
            try Task.checkCancellation()
            guard revision == MusicLibrarySync.shared.revision else { throw CancellationError() }
            entry.libraryNeedsRetry = !unanswered.isEmpty
            return sections
        } catch {
            if !Task.isCancelled && revision == MusicLibrarySync.shared.revision { entry.libraryNeedsRetry = true }
            throw error
        }
    }

    private func prefetch(_ sections: [MusicHomeSection]) {
        let visible = sections.prefix(2).flatMap { $0.items.prefix(2) }
        AppleMusicCatalog.shared.prefetchAlbums(Array(visible.filter { $0.kind == .album && $0.isFromLibrary != true }.map(\.id).prefix(2)))
    }

    /// 起動直後の「あなたに」が描画できた場合だけ、新着の先読みを始める。
    func warmUp() {
        guard AppleMusicCatalog.isAuthorized, !didWarmUp else { return }
        didWarmUp = true
        Task(priority: .utility) { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard hasHomeSections, !isFresh(.newMusic) else { return }
            _ = try? await load(.newMusic)
        }
    }

    // MARK: - ホームを残す

    private struct SavedHome: Codable {
        var sections: [MusicHomeSection]
        var loadedAt: Date
    }

    private static func homeFile(isDemo: Bool) -> URL? {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        #if DEBUG
        if isDemo {
            guard MusicWorkspaceDemo.cachesHome else { return nil }
            return directory?.appendingPathComponent("music-home-workspace-demo.json")
        }
        #endif
        return directory?.appendingPathComponent("music-home-albums-v2.json")
    }

    private static func loadSavedHome(from file: URL) async -> SavedHome? {
        return await Task.detached(priority: .utility) { () -> SavedHome? in
            guard let data = try? Data(contentsOf: file),
                  var saved = try? JSONDecoder().decode(SavedHome.self, from: data),
                  !saved.sections.isEmpty else { return nil }
            saved.sections = saved.sections.map { section in
                MusicHomeSection.Personal(rawValue: section.id)?.section(items: section.items, style: section.style) ?? section
            }
            saved.sections = MusicHomeSection.addingApplePlaylists(to: saved.sections)
            saved.sections = MusicRecentShelf(saved.sections).merging([])
            return saved
        }.value
    }

    private static func saveHome(_ sections: [MusicHomeSection], to file: URL) {
        let saved = SavedHome(sections: sections, loadedAt: Date())
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }
}
