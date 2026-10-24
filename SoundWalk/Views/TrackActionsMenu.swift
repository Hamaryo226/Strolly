import SwiftUI

/// 曲の「…」のメニューでできること
enum TrackAction {
    case addToLibrary
    case favorite(Bool)
    case addToPlaylist(LibraryPlaylistRef)
    case playNext
    case playLater
    case createStation
    case showCredits
}

/// 曲の「…」のメニューの中身と、その操作（アルバム・プレイリストのページで共通）。
/// お気に入りの曲とライブラリのプレイリストは、ページを開いたときに読んでおく（メニューは開く前に中身を決めるため）
@MainActor
@Observable
final class TrackActions {
    private(set) var favorites: Set<String> = []
    private(set) var playlists: [LibraryPlaylistRef] = []
    /// 「クレジットを表示」で出すもの
    var credits: SongCredits?
    /// 操作のあとに少しだけ出す知らせ（「ライブラリに追加しました」など）
    private(set) var message: String?
    private var messageTask: Task<Void, Never>?

    private var catalog: AppleMusicCatalog { .shared }

    /// ページの曲のお気に入りと、ライブラリのプレイリストを読む
    func load(trackIDs: [String]) async {
        async let favorites = catalog.favoriteSongs(ids: trackIDs)
        async let playlists = catalog.editableLibraryPlaylists()
        self.favorites = await favorites
        self.playlists = await playlists
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func perform(_ action: TrackAction, trackID: String) {
        Task {
            do {
                switch action {
                case .addToLibrary:
                    try await catalog.addSongToLibrary(id: trackID)
                    show("ライブラリに追加しました")
                case .favorite(let on):
                    // 先に表示を変え、失敗したら戻す
                    if on { favorites.insert(trackID) } else { favorites.remove(trackID) }
                    do {
                        try await catalog.setFavorite(songID: trackID, on)
                        show(on ? "お気に入りに追加しました" : "お気に入りから削除しました")
                    } catch {
                        if on { favorites.remove(trackID) } else { favorites.insert(trackID) }
                        throw error
                    }
                case .addToPlaylist(let playlist):
                    try await catalog.addSong(id: trackID, toPlaylist: playlist.id)
                    show("「\(playlist.name)」に追加しました")
                case .playNext:
                    try await catalog.enqueue(songID: trackID, next: true)
                    show("次に再生します")
                case .playLater:
                    try await catalog.enqueue(songID: trackID, next: false)
                    show("あとで再生します")
                case .createStation:
                    try await catalog.playStation(forSong: trackID)
                case .showCredits:
                    credits = try await catalog.credits(songID: trackID)
                }
            } catch {
                show(PlayerSheet.message(for: error))
            }
        }
    }

    private func show(_ text: String) {
        messageTask?.cancel()
        withAnimation(.snappy(duration: 0.3)) { message = text }
        messageTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.3)) { message = nil }
        }
    }
}

/// 曲の「…」のメニューの中身。ミュージックアプリと同じく、いちばん上に「追加・お気に入り・共有」を横に並べ、
/// その下にプレイリストに追加・次に再生・あとに再生・ステーションを作成・クレジットを表示。
/// extra はページごとの項目（この曲から再生・アーティストを見るなど）で、いちばん下に置く
struct TrackMenuItems<Extra: View>: View {
    let trackID: String
    let shareURL: URL?
    let actions: TrackActions
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        let favorite = actions.isFavorite(trackID)
        ControlGroup {
            Button("追加", systemImage: "plus.circle") { actions.perform(.addToLibrary, trackID: trackID) }
            Button(favorite ? "お気に入り解除" : "お気に入り", systemImage: favorite ? "star.slash" : "star") {
                actions.perform(.favorite(!favorite), trackID: trackID)
            }
            if let shareURL {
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
                actions.perform(.playNext, trackID: trackID)
            }
            Button("あとに再生", systemImage: "text.line.last.and.arrowtriangle.forward") {
                actions.perform(.playLater, trackID: trackID)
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
    /// 曲の「…」のメニューの結果（クレジットのシートと、操作のあとの知らせ）を出す
    func trackActionsPresentation(_ actions: TrackActions) -> some View {
        modifier(TrackActionsPresentation(actions: actions))
    }
}

private struct TrackActionsPresentation: ViewModifier {
    @Bindable var actions: TrackActions

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.credits) { SongCreditsSheet(credits: $0) }
            .overlay(alignment: .top) {
                if let message = actions.message {
                    Text(message)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassCard(cornerRadius: 22)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityAddTraits(.isStaticText)
                }
            }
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
