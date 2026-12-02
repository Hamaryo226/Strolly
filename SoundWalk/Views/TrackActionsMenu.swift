import MusicKit
import SwiftUI

/// 曲の「…」のメニューでできること
enum TrackAction {
    case addToLibrary
    case addToFavorites
    case favorite(Bool?)
    case addToPlaylist(LibraryPlaylistRef)
    case playNext
    case playLater
    case createStation
    case showCredits
}

/// 曲の「…」のメニューの中身と、その操作（アルバム・プレイリストのページで共通）。
/// お気に入りの曲とライブラリのプレイリストを、メニューを開く前に読み込み、変更通知でも更新する。
@MainActor
@Observable
final class TrackActions {
    private var ratings: [String: Bool] = [:]
    private(set) var playlists: [LibraryPlaylistRef] = []
    private(set) var visibleTrackIDs: Set<String> = []
    /// 「クレジットを表示」で出すもの
    var credits: SongCredits?
    @ObservationIgnored private var ratingLoadID: UInt64 = 0
    @ObservationIgnored private var playlistLoadID: UInt64 = 0
    @ObservationIgnored private var favoriteEdit: UInt64 = 0
    @ObservationIgnored private var editingFavorites: Set<String> = []
    @ObservationIgnored private var visibleCounts: [String: Int] = [:]

    private var catalog: AppleMusicCatalog { .shared }

    /// ページの曲のお気に入りと、ライブラリのプレイリストを読む
    func load(trackIDs: [String]) async {
        async let favorites: Void = refreshFavorites(ids: trackIDs, keepsPrevious: false)
        async let playlists: Void = refreshPlaylists()
        _ = await (favorites, playlists)
    }

    func refreshFavorites(ids: [String], keepsPrevious: Bool) async {
        ratingLoadID &+= 1
        let request = ratingLoadID
        let edit = favoriteEdit
        guard let result = try? await catalog.favoriteSongs(ids: ids),
              !Task.isCancelled, request == ratingLoadID, edit == favoriteEdit else { return }
        var updated = keepsPrevious ? ratings : [:]
        for id in ids where !editingFavorites.contains(id) { updated[id] = result.contains(id) }
        if updated != ratings { ratings = updated }
    }

    func refreshPlaylists() async {
        playlistLoadID &+= 1
        let request = playlistLoadID
        guard let result = try? await catalog.editableLibraryPlaylists(), !Task.isCancelled, request == playlistLoadID else { return }
        if playlists != result { playlists = result }
    }

    func favoriteStatus(_ id: String) -> Bool? { ratings[id] }
    func isFavorite(_ id: String) -> Bool { favoriteStatus(id) == true }

    func appeared(_ id: String) {
        visibleCounts[id, default: 0] += 1
        if visibleCounts[id] == 1 { visibleTrackIDs.insert(id) }
    }

    func disappeared(_ id: String) {
        guard let count = visibleCounts[id] else { return }
        if count > 1 { visibleCounts[id] = count - 1 }
        else {
            visibleCounts[id] = nil
            visibleTrackIDs.remove(id)
        }
    }

    func perform(_ action: TrackAction, trackID: String, libraryTrack: Track? = nil) {
        Task {
            do {
                switch action {
                case .addToLibrary:
                    try await catalog.addSongToLibrary(id: trackID)
                    show("ライブラリに追加しました")
                case .addToFavorites:
                    #if DEBUG
                    if DemoSettings.isPlaybackEnabled {
                        DemoPlayer.shared.setSaved(true, trackID: trackID)
                        show("お気に入りに追加しました")
                        return
                    }
                    #endif
                    try await catalog.addSongToFavorites(id: trackID)
                    show("お気に入りに追加しました")
                case .favorite(let on): try await setFavorite(on, for: trackID)
                case .addToPlaylist(let playlist):
                    try await catalog.addSong(id: trackID, toPlaylist: playlist.id)
                    show("「\(playlist.name)」に追加しました")
                case .playNext:
                    try await catalog.enqueue(songID: trackID, next: true, libraryTrack: libraryTrack)
                    show("次に再生します")
                case .playLater:
                    try await catalog.enqueue(songID: trackID, next: false, libraryTrack: libraryTrack)
                    show("あとで再生します")
                case .createStation:
                    try await catalog.playStation(forSong: trackID)
                case .showCredits:
                    credits = try await catalog.credits(songID: trackID)
                }
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    private func setFavorite(_ requested: Bool?, for id: String) async throws {
        guard editingFavorites.insert(id).inserted else { return }
        favoriteEdit &+= 1
        defer {
            favoriteEdit &+= 1
            editingFavorites.remove(id)
        }
        var previous = favoriteStatus(id)
        let on: Bool
        if let requested { on = requested }
        else {
            // 状態の取得とメニューの操作が重なっても、実際の評価を反転する。
            let existing = try await catalog.favoriteSongs(ids: [id]).contains(id)
            previous = existing
            on = !existing
        }
        ratings[id] = on
        do { try await catalog.setFavorite(songID: id, on) }
        catch {
            ratings[id] = previous
            throw error
        }
        if on, MusicLinks.isCatalogID(id) { try await catalog.addSongToLibrary(id: id) }
        show(on ? "お気に入りに追加しました" : "お気に入りから削除しました")
    }

    /// 操作のあとに少しだけ出す知らせ（「ライブラリに追加しました」など。画面の上から出す）
    private func show(_ text: String) {
        TopBanner.shared.done(text)
    }
}

/// 曲の「…」のメニューの中身。ミュージックアプリと同じく、いちばん上に「追加・お気に入り・共有」を横に並べ、
/// その下にプレイリストに追加・次に再生・あとに再生・ステーションを作成・クレジットを表示。
/// extra はページごとの項目（この曲から再生・アーティストを見るなど）で、いちばん下に置く
struct TrackMenuItems<Extra: View>: View {
    let trackID: String
    let shareURL: URL?
    let actions: TrackActions
    /// 共有の画像に描くもの（あれば、共有で画像を確かめる画面を出す。なければリンクだけ送る）
    var share: MusicShareItem? = nil
    var libraryTrack: Track? = nil
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        let favorite = actions.favoriteStatus(trackID)
        ControlGroup {
            Button("追加", systemImage: "plus.circle") { actions.perform(.addToLibrary, trackID: trackID) }
            Button(favorite == true ? "お気に入り解除" : favorite == false ? "お気に入り" : "お気に入りを変更",
                   systemImage: favorite == true ? "star.slash" : "star") {
                actions.perform(.favorite(favorite.map { !$0 }), trackID: trackID)
            }
            if let share, share.url != nil {
                Button("共有", systemImage: "square.and.arrow.up") { MusicShareView.present(share) }
            } else if let shareURL {
                ShareLink(item: shareURL) { Label("共有", systemImage: "square.and.arrow.up") }
            }
        }
        Section {
            Menu {
                if actions.playlists.isEmpty {
                    Text("追加できるプレイリストがありません")
                }
                ForEach(actions.playlists) { playlist in
                    Button(playlist.name) { actions.perform(.addToPlaylist(playlist), trackID: trackID) }
                }
            } label: {
                Label("プレイリストに追加", systemImage: "text.badge.plus")
            }
        }
        Section {
            Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                actions.perform(.playNext, trackID: trackID, libraryTrack: libraryTrack)
            }
            Button("あとに再生", systemImage: "text.line.last.and.arrowtriangle.forward") {
                actions.perform(.playLater, trackID: trackID, libraryTrack: libraryTrack)
            }
            Button("ステーションを作成", systemImage: "dot.radiowaves.left.and.right") {
                actions.perform(.createStation, trackID: trackID)
            }
        }
        Section {
            Button("クレジットを表示", systemImage: "info.circle") { actions.perform(.showCredits, trackID: trackID) }
        }
        Section { extra() }
    }
}

extension View {
    @MainActor
    func refreshesTrackActions(_ actions: TrackActions, trackIDs: [String]?) -> some View {
        let key = TrackActionsLoadKey(trackIDs: trackIDs, revision: trackIDs == nil ? 0 : MusicLibrarySync.shared.revision)
        return task(id: key) {
            if let ids = key.trackIDs { await actions.load(trackIDs: ids) }
        }
    }

    func refreshesVisibleTrackActions(_ actions: TrackActions, isVisible: Bool,
                                     orderedTrackIDs: @escaping @MainActor () -> [String]) -> some View {
        modifier(VisibleTrackActionsRefresh(actions: actions, isVisible: isVisible, orderedTrackIDs: orderedTrackIDs))
    }

    func trackActionsRow(_ actions: TrackActions, trackID: String) -> some View {
        modifier(TrackActionsRow(actions: actions, trackID: trackID))
    }

    /// 曲の「…」のメニューの結果（クレジットのシートと、操作のあとの知らせ）を出す
    func trackActionsPresentation(_ actions: TrackActions) -> some View {
        modifier(TrackActionsPresentation(actions: actions))
    }
}

private struct TrackActionsLoadKey: Equatable {
    let trackIDs: [String]?
    let revision: UInt64
}

private struct VisibleTrackActionsRefresh: ViewModifier {
    private struct Request: Equatable {
        let visibleIDs: Set<String>
        let revision: UInt64
    }

    let actions: TrackActions
    let isVisible: Bool
    let orderedTrackIDs: @MainActor () -> [String]
    @Environment(\.isAppPageActive) private var isPageActive

    func body(content: Content) -> some View {
        let isActive = isPageActive && isVisible
        let revision = isActive ? MusicLibrarySync.shared.revision : nil
        let ids = isActive ? actions.visibleTrackIDs : []
        let request = ids.isEmpty ? nil : Request(visibleIDs: ids, revision: revision ?? 0)
        content
            .task(id: revision, priority: .utility) {
                if revision != nil { await actions.refreshPlaylists() }
            }
            .task(id: request, priority: .utility) {
                guard let request else { return }
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return }
                let ids = ratingBatch(visible: request.visibleIDs, in: orderedTrackIDs())
                if !ids.isEmpty { await actions.refreshFavorites(ids: ids, keepsPrevious: true) }
            }
    }

    private func ratingBatch(visible: Set<String>, in orderedIDs: [String]) -> [String] {
        let firstBatchSize = 16
        let nextBatchSize = 32
        var remaining = visible
        var starts: Set<Int> = []
        // 繰り返し入っている曲の評価は共有する。最初の位置だけを使って照会する範囲を選ぶ。
        for (index, id) in orderedIDs.enumerated() where remaining.remove(id) != nil {
            let start = index < firstBatchSize ? 0
                : firstBatchSize + (index - firstBatchSize) / nextBatchSize * nextBatchSize
            starts.insert(start)
            if remaining.isEmpty { break }
        }
        return starts.sorted().flatMap { start in
            let count = start == 0 ? firstBatchSize : nextBatchSize
            return orderedIDs[start..<min(start + count, orderedIDs.count)]
        }
    }
}

private struct TrackActionsRow: ViewModifier {
    let actions: TrackActions
    let trackID: String
    @State private var registered: String?

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18.0, *) {
                content.onScrollVisibilityChange(threshold: 0.2) { visible in
                    update(to: visible ? trackID : nil)
                }
            } else {
                content.onAppear { update(to: trackID) }
            }
        }
        .onDisappear { update(to: nil) }
        .onChange(of: trackID) { _, id in if registered != nil { update(to: id) } }
    }

    private func update(to id: String?) {
        guard registered != id else { return }
        if let registered { actions.disappeared(registered) }
        registered = id
        if let id { actions.appeared(id) }
    }
}

private struct TrackActionsPresentation: ViewModifier {
    @Bindable var actions: TrackActions

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.credits) { SongCreditsSheet(credits: $0) }
    }
}

/// 「クレジットを表示」のシート（曲名・アーティスト・作曲・アルバム・ジャンル・発売日など）
private struct SongCreditsSheet: View {
    let credits: SongCredits
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(credits.title).font(.headline)
                        Text(credits.artist).foregroundStyle(.secondary)
                    }
                }
                Section("演奏") {
                    LabeledContent("アーティスト", value: credits.artist)
                }
                if credits.composer != nil || credits.work != nil {
                    Section("作詞・作曲") {
                        if let composer = credits.composer { LabeledContent("作曲", value: composer) }
                        if let work = credits.work { LabeledContent("作品", value: work) }
                    }
                }
                Section("情報") {
                    if let album = credits.album { LabeledContent("アルバム", value: album) }
                    if !credits.genres.isEmpty { LabeledContent("ジャンル", value: credits.genres.joined(separator: "、")) }
                    if let date = credits.releaseDate {
                        LabeledContent("発売日", value: date.formatted(.dateTime.year().month().day()))
                    }
                    if let ms = credits.durationMs {
                        LabeledContent("長さ", value: String(format: "%d:%02d", ms / 60_000, ms / 1000 % 60))
                    }
                    if let isrc = credits.isrc { LabeledContent("ISRC", value: isrc) }
                }
            }
            .navigationTitle("クレジット")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
