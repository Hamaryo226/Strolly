import MusicKit
import SoundWalkCore
import SwiftUI

/// ミュージックのタブ（Apple Music を使うとき。地図の右上の音符の家のボタンから開く）。
/// ミュージックアプリのホームと同じく、「最近再生した項目」・あなたへのおすすめ・ライブラリのプレイリストを
/// 横に送れる並びで出す。上の検索欄で Apple Music のカタログを探せる（曲・アーティスト・アルバム・プレイリスト）。
/// アルバム・アーティストは既存のページへ、プレイリストはプレイリストのページへ移る。曲・ステーションはその場で再生する
/// （どれもアプリの中のプレイヤーで鳴らす）
struct MusicHomeView: View {
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @State private var sections: [MusicHomeSection]?
    @State private var loadError: String?
    @State private var query = ""
    @State private var results: MusicSearchResults?
    @State private var isSearching = false
    @State private var next: MusicRoute?
    @State private var playingID: String?
    @State private var errorText: String?

    var body: some View {
        Group {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else if let sections {
                home(sections)
            } else if let loadError {
                ContentUnavailableView {
                    Label("ホームを読み込めません", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("もう一度") { Task { await load() } }
                }
            } else {
                ProgressView("読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("ホーム")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "アーティスト、曲、アルバムなど")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 20)
                }
                if model.coordinator.isRecording {
                    NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 8)
        }
        .navigationDestination(item: $next) { MusicPage(route: $0, onOpenPlayer: onOpenPlayer) }
        .task { if sections == nil { await load() } }
        // 打つのが止まってから探す
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { isSearching = false }
            do {
                let found = try await AppleMusicCatalog.shared.search(term)
                if !Task.isCancelled { results = found }
            } catch {
                if !Task.isCancelled { errorText = PlayerSheet.message(for: error) }
            }
        }
    }

    // MARK: - ホーム

    private func home(_ sections: [MusicHomeSection]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if sections.isEmpty {
                    ContentUnavailableView("まだ何もありません", systemImage: "music.note.house",
                                           description: Text("Apple Musicで曲を聴くと、ここにおすすめが並びます。上の検索欄から探すこともできます。"))
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title)
                            .font(.title2.bold())
                            .padding(.horizontal, 20)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(section.items) { item in
                                    Button { open(item) } label: { card(item) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.horizontal, 20)
                        }
                        .scrollIndicators(.hidden)
                        .scrollTargetBehavior(.viewAligned)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable { await load() }
    }

    /// 横に並べる1枚（ジャケット・名前・アーティスト）
    private func card(_ item: MusicShelfItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MusicArtwork(artwork: item.artwork, size: 160, circle: item.kind == .artist)
                .overlay(alignment: .bottomTrailing) {
                    if item.kind == .station {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption.bold())
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(6)
                    }
                    if playingID == item.id {
                        ProgressView().padding(8).background(.ultraThinMaterial, in: Circle()).padding(6)
                    }
                }
            Text(item.title)
                .font(.subheadline)
                .lineLimit(1)
            if let subtitle = item.subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 160, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - 検索

    @ViewBuilder
    private var searchResults: some View {
        if let results, !results.isEmpty {
            List {
                resultSection("曲", results.songs)
                resultSection("アーティスト", results.artists)
                resultSection("アルバム", results.albums)
                resultSection("プレイリスト", results.playlists)
            }
            .listStyle(.plain)
        } else if isSearching || results == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView.search(text: query)
        }
    }

    @ViewBuilder
    private func resultSection(_ title: String, _ items: [MusicShelfItem]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    Button { open(item) } label: { resultRow(item) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func resultRow(_ item: MusicShelfItem) -> some View {
        let isCurrent = item.kind == .song && model.coordinator.nowPlaying?.track.id == item.id
        return HStack(spacing: 12) {
            MusicArtwork(artwork: item.artwork, size: 48, circle: item.kind == .artist)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if playingID == item.id {
                ProgressView().controlSize(.small)
            } else if isCurrent {
                NowPlayingIndicator(isPlaying: model.coordinator.nowPlaying?.isPlaying == true, color: .accentColor, height: 13)
            } else if item.kind != .song {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - 操作

    private func open(_ item: MusicShelfItem) {
        errorText = nil
        switch item.kind {
        case .album: next = .album(item.id)
        case .playlist: next = .playlist(item.id)
        case .artist: next = .artist(SpotifyArtistRef(id: item.id, name: item.title))
        case .song: play(item) { try await model.playAppleMusicSong(id: item.id) }
        case .station: play(item) { try await model.playStation(id: item.id) }
        }
    }

    private func play(_ item: MusicShelfItem, _ action: @escaping () async throws -> Void) {
        guard playingID == nil else { return }
        playingID = item.id
        Task {
            defer { playingID = nil }
            do {
                try await action()
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            sections = try await AppleMusicCatalog.shared.homeSections()
        } catch {
            loadError = PlayerSheet.message(for: error)
        }
    }
}

/// プレイリストのページ。見た目はアルバムのページに合わせる（大きなジャケット・名前・作った人・
/// シャッフルと再生のボタン・曲の一覧）。背景はジャケットの色を暗くしたもの
struct PlaylistPage: View {
    let playlistID: String
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @State private var page: MusicPlaylistPage?
    @State private var loadError: String?
    @State private var playingID: String?
    @State private var errorText: String?
    @State private var showsTitle = false

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }

    private var background: Color {
        page?.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? Color(white: 0.12)
    }

    var body: some View {
        Group {
            if let page {
                content(page)
            } else if let loadError {
                ContentUnavailableView {
                    Label("プレイリストを読み込めません", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("もう一度") { Task { await load() } }
                }
            } else {
                ProgressView("読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // ジャケットの色は明るいこともあるので、少し暗くして白い文字を読めるようにする
        .background(ZStack { background; Color.black.opacity(0.4) }.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .navigationTitle(showsTitle ? (page?.name ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording {
                NowPlayingBar(nowPlaying: nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .task(id: playlistID) { await load() }
    }

    private func content(_ page: MusicPlaylistPage) -> some View {
        List {
            header(page)
                .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 260 } action: { hidden in
                    withAnimation(.easeInOut(duration: 0.2)) { showsTitle = hidden }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
                row(track, index: index)
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(.white.opacity(0.15))
            }
            Text("\(page.tracks.count)曲、\(page.durationMs / 60_000)分")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.vertical, 16)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func header(_ page: MusicPlaylistPage) -> some View {
        VStack(spacing: 4) {
            MusicArtwork(artwork: page.artwork, size: 260)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                .padding(.top, 8)
                .padding(.bottom, 18)
            Text(page.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            if let curator = page.curator {
                Text(curator)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 18) {
                Button { play(page, from: 0, shuffle: true) } label: {
                    Image(systemName: "shuffle")
                        .font(.title3.weight(.semibold))
                        .frame(width: 54, height: 54)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("シャッフル再生")
                Button { play(page, from: 0, shuffle: false) } label: {
                    Label("再生", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(width: 180, height: 54)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                Color.clear.frame(width: 54, height: 54)
            }
            .disabled(page.tracks.isEmpty || playingID != nil)
            .padding(.top, 18)
            .padding(.bottom, 10)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    private func row(_ track: MusicShelfItem, index: Int) -> some View {
        let isCurrent = nowPlaying?.track.id == track.id
        return HStack(spacing: 12) {
            MusicArtwork(artwork: track.artwork, size: 44)
                .overlay {
                    if playingID == track.id {
                        ProgressView().controlSize(.mini)
                    } else if isCurrent {
                        Color.black.opacity(0.45)
                        NowPlayingIndicator(isPlaying: nowPlaying?.isPlaying == true, color: .white, height: 13)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let artist = track.subtitle {
                    Text(artist).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
        }
        .foregroundStyle(.white)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .onTapGesture { if let page { play(page, from: index, shuffle: false) } }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("プレイリストのこの曲から再生")
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
    }

    private func play(_ page: MusicPlaylistPage, from index: Int, shuffle: Bool) {
        guard playingID == nil, page.tracks.indices.contains(index) else { return }
        playingID = page.tracks[index].id
        errorText = nil
        Task {
            defer { playingID = nil }
            do {
                try await model.playPlaylist(id: page.id, from: index, shuffle: shuffle)
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            page = try await AppleMusicCatalog.shared.playlistPage(id: playlistID)
        } catch {
            loadError = PlayerSheet.message(for: error)
        }
    }
}

/// MusicKit のジャケット（ライブラリの項目の画像も描ける）。なければ音符の印
struct MusicArtwork: View {
    let artwork: MusicKit.Artwork?
    let size: CGFloat
    var circle = false

    var body: some View {
        Group {
            if let artwork {
                ArtworkImage(artwork, width: size, height: size)
            } else {
                Color.secondary.opacity(0.2)
                    .overlay(Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size > 100 ? 8 : 5, style: .continuous)))
    }
}
