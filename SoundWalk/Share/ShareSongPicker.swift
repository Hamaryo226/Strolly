import MusicKit
import SwiftUI

/// 選択だけを行う。検索結果を押しても再生状態やキューを変更しない。
struct ShareSongPicker: View {
    let onSelect: (MusicShareItem, Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var library = false
    @State private var authorization = MusicAuthorization.currentStatus
    @State private var requestingAccess = false
    @State private var songs: [Choice] = []
    @State private var searching = false
    @State private var error: String?
    @State private var retry = 0

    private struct Choice: Identifiable {
        let item: MusicShareItem
        let duration: Int?
        var id: String { item.trackID ?? item.title }
        init(_ song: Song) {
            item = MusicShareItem(kind: .song, title: song.title, subtitle: song.artistName, detail: song.albumTitle,
                                  artworkURL: song.artwork?.url(width: 1200, height: 1200),
                                  url: song.url ?? MusicLinks.trackURL(song.id.rawValue), trackID: song.id.rawValue)
            duration = song.duration.map { Int(($0 * 1000).rounded()) }
        }
        #if DEBUG
        init(item: MusicShareItem, duration: Int?) { self.item = item; self.duration = duration }
        #endif
    }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchKey: String { "\(library)-\(authorization)-\(retry)-\(term)" }
    private var canSearch: Bool {
        #if DEBUG
        if ShareEditorDemo.isEnabled && ProcessInfo.processInfo.arguments.contains("--share-song-fixture") { return true }
        #endif
        return authorization == .authorized
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("検索する場所", selection: $library) {
                    Text("Apple Music").tag(false)
                    Text("ライブラリ").tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal, 20).padding(.vertical, 12)
                .accessibilityIdentifier("share.song.scope")
                content
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("楽曲を選ぶ")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "曲名・アーティスト名")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            }
        }
        .tint(.pink)
        .task(id: searchKey) { await search() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            authorization = MusicAuthorization.currentStatus
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private var content: some View {
        if !canSearch {
            ContentUnavailableView {
                Label("Apple Musicにアクセス", systemImage: "music.note")
            } description: {
                Text("楽曲を検索して、写真に添える曲を選べます。")
            } actions: {
                if authorization == .notDetermined {
                    Button(requestingAccess ? "確認中…" : "アクセスを許可") {
                        requestingAccess = true
                        Task { authorization = await MusicAuthorization.request(); requestingAccess = false }
                    }
                    .buttonStyle(.borderedProminent).disabled(requestingAccess)
                } else {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.buttonStyle(.bordered)
                }
            }
        } else if term.isEmpty {
            ContentUnavailableView("好きな曲を探す", systemImage: "magnifyingglass", description: Text("曲名やアーティスト名で検索してください。選んでも曲は再生されません。"))
        } else if searching {
            ProgressView("楽曲を検索中…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error {
            ContentUnavailableView {
                Label("検索できませんでした", systemImage: "wifi.exclamationmark")
            } description: { Text(error) } actions: {
                Button("再試行") { retry += 1 }.buttonStyle(.bordered)
            }
        } else if songs.isEmpty {
            ContentUnavailableView.search(text: term)
        } else {
            List(songs) { song in
                Button { onSelect(song.item, song.duration) } label: {
                    HStack(spacing: 12) {
                        Artwork(url: song.item.artworkURL, size: 48, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(song.item.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                            Text(song.item.subtitle ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "plus.circle").foregroundStyle(.pink).font(.title3)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share.song.result.\(song.id)")
            }
            .listStyle(.plain).scrollDismissesKeyboard(.interactively)
        }
    }

    private func search() async {
        songs = []
        error = nil
        searching = false
        guard canSearch, !term.isEmpty else { return }
        searching = true
        do {
            try await Task.sleep(for: .milliseconds(300))
            #if DEBUG
            if ShareEditorDemo.isEnabled && ProcessInfo.processInfo.arguments.contains("--share-song-fixture") {
                songs = [Choice(item: ShareCardDemo.song, duration: 180_000), Choice(item: ShareCardDemo.longSong, duration: 240_000)]
                searching = false
                return
            }
            #endif
            let found: [Song]
            if library {
                var request = MusicLibrarySearchRequest(term: term, types: [Song.self])
                request.limit = 25
                found = Array(try await request.response().songs)
            } else {
                var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
                request.limit = 25
                found = Array(try await request.response().songs)
            }
            try Task.checkCancellation()
            found.forEach { AppleMusicCatalog.shared.rememberSong($0) }
            songs = found.map { Choice($0) }
            searching = false
        } catch {
            guard !Task.isCancelled else { return }
            searching = false
            self.error = "通信状態とApple Musicへのアクセス許可を確認してください。"
        }
    }
}
