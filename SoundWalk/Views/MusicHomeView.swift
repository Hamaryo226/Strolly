import MusicKit
import SoundWalkCore
import SwiftUI

/// ミュージックのタブ（Apple Music を使うとき。地図の右上の音符の家のボタンから開く）。見た目はミュージックアプリに合わせる:
/// - ホーム: いちばん上に「トップピック」を大きなカード（ジャケットの下にジャケットの色の帯）で、その下に「最近再生した項目」・
///   あなたへのおすすめ・ライブラリのプレイリストを横に送れる並びで出す。段の見出し（＞付き）をタップすると全部を並べたページへ
/// - 検索: 検索欄をタップすると、最近検索した語と「カテゴリーを探す」（ジャンルの色のタイル。タップでジャンルの人気の曲など）。
///   打っている間は検索語の候補と合いそうな項目、決めると「トップ結果・アーティスト・アルバム・曲…」の切り替えで結果を出す
/// アルバム・アーティストは既存のページへ、プレイリストはプレイリストのページへ移る。曲・ステーションはその場で再生する
/// （どれもアプリの中のプレイヤーで鳴らす）
struct MusicHomeView: View {
    /// 検索の出し方
    enum SearchStyle {
        /// ホームの上に検索欄（横に送るページ。iOS 25 まで）
        case inline
        /// 検索欄を出さない（タブバーの「検索」のタブで探す。iOS 26 から）
        case none
        /// 「検索」のタブ。初めからカテゴリーと検索を出し、検索欄はタブバーに出る
        case tab
    }

    /// 検索するところ（「検索」のタブの「Apple Music」と「ライブラリ」の切り替え）
    enum SearchScope: Hashable {
        case catalog, library
    }

    var onOpenPlayer: () -> Void = {}
    var searchStyle: SearchStyle = .inline
    /// 増えたら検索欄にフォーカスする（「検索」のタブを出しているときに、もう一度そのタブをタップした）
    var focusRequest = 0

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @State private var sections: [MusicHomeSection]?
    @State private var loadError: String?
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var scope: SearchScope = .catalog
    /// 新着・ラジオ・ライブラリのページ
    @State private var browsePage: MusicBrowseSource?
    /// 決めた（キーボードの検索を押した・候補を選んだ）検索語。nil なら打っている途中（候補を出す）
    @State private var submitted: String?
    @State private var suggestions: MusicSearchSuggestions?
    @State private var results: MusicSearchResults?
    @State private var category: SearchCategory = .top
    @State private var isSearching = false
    @State private var next: MusicRoute?
    @State private var shelf: MusicHomeSection?
    @State private var genre: MusicGenreTile?
    @State private var playingID: String?
    @State private var errorText: String?
    @AppStorage("musicRecentSearches") private var recentStore = ""

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Group {
            if searchStyle == .tab || isSearchPresented || !term.isEmpty {
                searchContent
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
        .navigationTitle(searchStyle == .tab ? "検索" : "ホーム")
        .navigationBarTitleDisplayMode(.large)
        .modifier(MusicSearchField(style: searchStyle, query: $query, isPresented: $isSearchPresented, scope: $scope))
        .onChange(of: focusRequest) { isSearchPresented = true }
        .onSubmit(of: .search) { submit(term) }
        .onChange(of: query) {
            // 決めたあとで語を変えたら、また候補を出す
            if let submitted, submitted != term { self.submitted = nil }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 20)
                }
                if model.coordinator.isRecording && showsNowPlayingBar {
                    NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 8)
        }
        .navigationDestination(item: $next) { MusicPage(route: $0, onOpenPlayer: onOpenPlayer) }
        .navigationDestination(item: $shelf) { MusicShelfPage(section: $0, onOpenPlayer: onOpenPlayer) }
        .navigationDestination(item: $genre) { MusicGenrePage(genre: $0, onOpenPlayer: onOpenPlayer) }
        .navigationDestination(item: $browsePage) { MusicGenrePage(source: $0, onOpenPlayer: onOpenPlayer) }
        .task { if sections == nil { await load() } }
        // 打っている間の候補（打つのが止まってから）
        .task(id: SearchKey(term: term, scope: scope)) {
            guard !term.isEmpty, submitted == nil || scope == .library else { suggestions = nil; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            // ライブラリは候補を出さず、打つのが止まったらそのまま探す
            if scope == .library {
                suggestions = nil
                submitted = term
                return
            }
            if let found = try? await AppleMusicCatalog.shared.searchSuggestions(term), !Task.isCancelled {
                suggestions = found
            }
        }
        // 決めた語の結果
        .task(id: SearchKey(term: submitted ?? "", scope: scope)) {
            guard let submitted else { results = nil; return }
            isSearching = true
            defer { isSearching = false }
            do {
                let found = scope == .library ? try await AppleMusicCatalog.shared.searchLibrary(submitted)
                    : try await AppleMusicCatalog.shared.search(submitted)
                guard !Task.isCancelled else { return }
                results = found
                category = SearchCategory.allCases.first { !found.items(in: $0).isEmpty } ?? .top
            } catch {
                if !Task.isCancelled { errorText = PlayerSheet.message(for: error) }
            }
        }
    }

    // MARK: - ホーム

    private func home(_ sections: [MusicHomeSection]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                // ミュージックアプリのタブと同じ、新着・ラジオ・ライブラリ
                MusicBrowseButtons { browsePage = $0 }
                if sections.isEmpty {
                    ContentUnavailableView("まだ何もありません", systemImage: "music.note.house",
                                           description: Text("Apple Musicで曲を聴くと、ここにおすすめが並びます。"))
                }
                ForEach(sections) { section in
                    MusicShelfView(section: section, playingID: playingID, onOpen: open, onSeeAll: { shelf = section })
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable { await load() }
    }

    // MARK: - 検索

    @ViewBuilder
    private var searchContent: some View {
        if term.isEmpty {
            browse
        } else if submitted == nil {
            suggestionList
        } else {
            searchResults
        }
    }

    /// 検索欄をタップしたとき: 最近検索した語と、カテゴリー（ジャンル）
    private var browse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !recentSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("最近検索した項目").font(.title3.bold())
                            Spacer()
                            Button("消去") { recentStore = "" }
                                .font(.subheadline)
                        }
                        .padding(.bottom, 6)
                        ForEach(recentSearches, id: \.self) { recent in
                            Button { pick(recent) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    Text(recent).foregroundStyle(.primary)
                                    Spacer()
                                }
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 32)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                MusicGenreGrid { genre = $0 }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    /// 打っている途中: 検索語の候補と、合いそうな項目
    private var suggestionList: some View {
        List {
            if let suggestions {
                ForEach(suggestions.terms) { suggestion in
                    Button { pick(suggestion.searchTerm) } label: {
                        Label { Text(suggestion.displayTerm).foregroundStyle(.primary) } icon: {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(suggestions.top) { item in
                    Button { open(item) } label: { MusicResultRow(item: item, playingID: playingID) }
                        .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder
    private var searchResults: some View {
        if let results, !results.isEmpty {
            List {
                Section {
                    ForEach(results.items(in: category)) { item in
                        Button { open(item) } label: { MusicResultRow(item: item, playingID: playingID) }
                            .buttonStyle(.plain)
                    }
                } header: {
                    categoryPicker(results)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        } else if isSearching || results == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView.search(text: submitted ?? term)
        }
    }

    /// 「トップ結果・アーティスト・アルバム・曲…」の切り替え（結果のある種類だけ）
    private func categoryPicker(_ results: MusicSearchResults) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(SearchCategory.allCases.filter { !results.items(in: $0).isEmpty }, id: \.self) { item in
                    let selected = item == category
                    Button { withAnimation(.snappy) { category = item } } label: {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .listRowInsets(EdgeInsets())
        .textCase(nil)
    }

    private var recentSearches: [String] {
        recentStore.split(separator: "\n").map(String.init)
    }

    /// 候補や最近の語を選んだ: 欄に入れて、その語で探す
    private func pick(_ text: String) {
        query = text
        submit(text)
    }

    private func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        submitted = text
        // 最近検索した語（新しい順に10個まで）
        recentStore = ([text] + recentSearches.filter { $0 != text }).prefix(10).joined(separator: "\n")
    }

    // MARK: - 操作

    private func open(_ item: MusicShelfItem) {
        errorText = nil
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    errorText = "Apple Musicのカタログに見つかりません"
                }
            }
            return
        }
        if let route = MusicItemAction.route(for: item) {
            next = route
            return
        }
        guard playingID == nil else { return }
        playingID = item.id
        Task {
            defer { playingID = nil }
            do {
                try await MusicItemAction.play(item, model: model)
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

/// 検索の結果の種類の切り替え
enum SearchCategory: CaseIterable, Hashable {
    case top, artists, albums, songs, playlists, stations

    var title: String {
        switch self {
        case .top: return "トップ結果"
        case .artists: return "アーティスト"
        case .albums: return "アルバム"
        case .songs: return "曲"
        case .playlists: return "プレイリスト"
        case .stations: return "ステーション"
        }
    }
}

extension MusicSearchResults {
    func items(in category: SearchCategory) -> [MusicShelfItem] {
        switch category {
        case .top: return top
        case .artists: return artists
        case .albums: return albums
        case .songs: return songs
        case .playlists: return playlists
        case .stations: return stations
        }
    }
}

/// 項目を開く・再生する（ホーム・すべて表示・ジャンルのページで共通）
@MainActor
enum MusicItemAction {
    /// 移るページ（アルバム・プレイリスト・アーティスト）。曲・ステーションは nil（その場で再生する）
    static func route(for item: MusicShelfItem) -> MusicRoute? {
        switch item.kind {
        case .album: return .album(item.id)
        case .playlist: return .playlist(item.id)
        case .artist: return .artist(ArtistRef(id: item.id, name: item.title))
        case .song, .station: return nil
        }
    }

    /// ライブラリのアルバム・アーティスト（ページはカタログから読むので、先にカタログで同じものを探す）
    static func needsCatalogMatch(_ item: MusicShelfItem) -> Bool {
        (item.kind == .album || item.kind == .artist) && !MusicLinks.isCatalogID(item.id)
    }

    /// カタログで同じものを探してから移るページ
    static func catalogRoute(for item: MusicShelfItem) async -> MusicRoute? {
        guard let found = await AppleMusicCatalog.shared.catalogItem(for: item) else { return nil }
        return route(for: found)
    }

    static func play(_ item: MusicShelfItem, model: AppModel) async throws {
        switch item.kind {
        case .song: try await model.playAppleMusicSong(id: item.id)
        case .station: try await model.playStation(id: item.id)
        default: break
        }
    }
}

/// ホームの1段。見出し（項目が多ければ「＞」付きで、タップで全部を並べたページへ）と、横に送れる並び
struct MusicShelfView: View {
    let section: MusicHomeSection
    let playingID: String?
    let onOpen: (MusicShelfItem) -> Void
    var onSeeAll: (() -> Void)?

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            switch section.style {
            case .chart:
                chart
            case .large, .shelf:
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: section.style == .large ? 12 : 14) {
                        ForEach(section.items) { item in
                            Button { onOpen(item) } label: {
                                if section.style == .large {
                                    MusicLargeCard(item: item, isLoading: playingID == item.id)
                                } else {
                                    MusicCard(item: item, isLoading: playingID == item.id)
                                }
                            }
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

    @ViewBuilder
    private var header: some View {
        let label = HStack(spacing: 4) {
            Text(section.title)
                .font(.title2.bold())
                .foregroundStyle(.primary)
            if onSeeAll != nil, section.items.count > 2 {
                Image(systemName: "chevron.right")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        if let onSeeAll, section.items.count > 2 {
            Button(action: onSeeAll) { label }
                .buttonStyle(.plain)
                .accessibilityHint("すべて表示")
        } else {
            label
        }
    }

    /// 順位付きの曲の一覧（4曲ずつの列を横に送る。ミュージックアプリのチャートと同じ）
    private var chart: some View {
        let ranked = Array(section.items.enumerated())
        let columns = stride(from: 0, to: ranked.count, by: 4).map { ranked[$0..<min($0 + 4, ranked.count)] }
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(columns.indices, id: \.self) { column in
                    VStack(spacing: 0) {
                        ForEach(columns[column], id: \.element.id) { index, item in
                            Button { onOpen(item) } label: {
                                HStack(spacing: 12) {
                                    MusicArtwork(artwork: item.artwork, size: 48)
                                    Text("\(index + 1)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 18)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).lineLimit(1)
                                        if let subtitle = item.subtitle {
                                            Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if playingID == item.id { ProgressView().controlSize(.small) }
                                }
                                .frame(height: 60)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in width - 60 }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

/// 横に並べる1枚（ジャケット・名前・アーティスト）
struct MusicCard: View {
    let item: MusicShelfItem
    var isLoading = false
    var size: CGFloat = 160

    var body: some View {
        VStack(alignment: item.kind == .artist ? .center : .leading, spacing: 4) {
            MusicArtwork(artwork: item.artwork, size: size, circle: item.kind == .artist)
                .overlay(alignment: .bottomTrailing) {
                    if item.kind == .station {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption.bold())
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(6)
                    }
                    if isLoading {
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
        .frame(width: size, alignment: item.kind == .artist ? .center : .leading)
        .contentShape(Rectangle())
    }
}

/// 「トップピック」の大きなカード。上に種類、ジャケットの下にジャケットの色の帯を付けて、そこに名前を出す
struct MusicLargeCard: View {
    let item: MusicShelfItem
    var isLoading = false
    static let width: CGFloat = 250

    private var band: Color { item.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? Color(white: 0.2) }
    private var primary: Color { item.artwork?.primaryTextColor.map { Color(cgColor: $0) } ?? .white }
    private var secondary: Color { item.artwork?.secondaryTextColor.map { Color(cgColor: $0) } ?? .white.opacity(0.7) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.kindLabel)
                .font(.footnote)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let artwork = item.artwork {
                        ArtworkImage(artwork, width: Self.width, height: Self.width)
                    } else {
                        Color.secondary.opacity(0.2)
                    }
                }
                .frame(width: Self.width, height: Self.width)
                .overlay {
                    if isLoading { ProgressView().padding(10).background(.ultraThinMaterial, in: Circle()) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundStyle(primary)
                        .lineLimit(2)
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(width: Self.width, height: 78, alignment: .topLeading)
            }
            .background(band)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .frame(width: Self.width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 検索の結果の1行（ジャケット・名前・「種類 · 作った人」）
struct MusicResultRow: View {
    let item: MusicShelfItem
    let playingID: String?

    @Environment(AppModel.self) private var model

    var body: some View {
        let isCurrent = item.kind == .song && model.coordinator.nowPlaying?.track.id == item.id
        HStack(spacing: 12) {
            MusicArtwork(artwork: item.artwork, size: 52, circle: item.kind == .artist)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                Text(item.searchSubtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if playingID == item.id {
                ProgressView().controlSize(.small)
            } else if isCurrent {
                NowPlayingIndicator(isPlaying: model.coordinator.nowPlaying?.isPlaying == true, color: .accentColor, height: 13)
            } else if item.kind != .song && item.kind != .station {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// 「カテゴリーを探す」: ジャンルを色のタイルで2列に並べる
struct MusicGenreGrid: View {
    let onOpen: (MusicGenreTile) -> Void

    @State private var tiles: [MusicGenreTile]?

    /// タイルの色（ミュージックアプリのカテゴリーのような、はっきりした色）
    private static let palette: [Color] = [
        Color(red: 0.98, green: 0.24, blue: 0.33), Color(red: 0.36, green: 0.31, blue: 0.95),
        Color(red: 1.0, green: 0.55, blue: 0.13), Color(red: 0.11, green: 0.62, blue: 0.55),
        Color(red: 0.75, green: 0.22, blue: 0.85), Color(red: 0.16, green: 0.5, blue: 0.96),
        Color(red: 0.86, green: 0.36, blue: 0.2), Color(red: 0.2, green: 0.66, blue: 0.33),
        Color(red: 0.93, green: 0.3, blue: 0.6), Color(red: 0.4, green: 0.42, blue: 0.5),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("カテゴリーを探す")
                .font(.title3.bold())
                .padding(.horizontal, 20)
            if let tiles {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        Button { onOpen(tile) } label: { self.tile(tile, color: Self.palette[index % Self.palette.count]) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }
        .task {
            guard tiles == nil else { return }
            tiles = (try? await AppleMusicCatalog.shared.genreTiles()) ?? []
        }
    }

    private func tile(_ tile: MusicGenreTile, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(color.gradient)
            .aspectRatio(1.6, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                Text(tile.name)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(12)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// ホームの段の「すべて表示」: 段の項目を2列に並べる
struct MusicShelfPage: View {
    let section: MusicHomeSection
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @State private var next: MusicRoute?
    @State private var playingID: String?
    @State private var errorText: String?

    var body: some View {
        GeometryReader { proxy in
            let size = (proxy.size.width - 20 * 2 - 14) / 2
            ScrollView {
                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20)
                }
                LazyVGrid(columns: [GridItem(.fixed(size), spacing: 14), GridItem(.fixed(size))], alignment: .leading,
                          spacing: 20) {
                    ForEach(section.items) { item in
                        Button { open(item) } label: { MusicCard(item: item, isLoading: playingID == item.id, size: size) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $next) { MusicPage(route: $0, onOpenPlayer: onOpenPlayer) }
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private func open(_ item: MusicShelfItem) {
        errorText = nil
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    errorText = "Apple Musicのカタログに見つかりません"
                }
            }
            return
        }
        if let route = MusicItemAction.route(for: item) {
            next = route
            return
        }
        guard playingID == nil else { return }
        playingID = item.id
        Task {
            defer { playingID = nil }
            do {
                try await MusicItemAction.play(item, model: model)
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }
}

/// ミュージックのタブから開く、段を並べたページ（中身はどこから読むか）
enum MusicBrowseSource: Hashable, Identifiable {
    /// ジャンル（「カテゴリーを探す」から）: そのジャンルのトップソング・人気のアルバム・プレイリスト
    case genre(MusicGenreTile)
    /// 新着・ラジオ・ライブラリ（ミュージックアプリのタブと同じもの）
    case newMusic, radio, library

    var id: String {
        switch self {
        case .genre(let genre): return "genre-\(genre.id)"
        case .newMusic: return "new"
        case .radio: return "radio"
        case .library: return "library"
        }
    }

    var title: String {
        switch self {
        case .genre(let genre): return genre.name
        case .newMusic: return "新着"
        case .radio: return "ラジオ"
        case .library: return "ライブラリ"
        }
    }

    var symbol: String {
        switch self {
        case .genre: return "square.grid.2x2.fill"
        case .newMusic: return "square.grid.2x2.fill"
        case .radio: return "dot.radiowaves.left.and.right"
        case .library: return "music.note.square.stack.fill"
        }
    }

    func load() async throws -> [MusicHomeSection] {
        let catalog = AppleMusicCatalog.shared
        switch self {
        case .genre(let genre): return try await catalog.genreSections(id: genre.id)
        case .newMusic: return try await catalog.newMusicSections()
        case .radio: return try await catalog.radioSections()
        case .library: return try await catalog.librarySections()
        }
    }
}

/// 段を並べたページ（ジャンル・新着・ラジオ・ライブラリ）
struct MusicGenrePage: View {
    let source: MusicBrowseSource
    var onOpenPlayer: () -> Void = {}

    init(genre: MusicGenreTile, onOpenPlayer: @escaping () -> Void = {}) {
        self.init(source: .genre(genre), onOpenPlayer: onOpenPlayer)
    }

    init(source: MusicBrowseSource, onOpenPlayer: @escaping () -> Void = {}) {
        self.source = source
        self.onOpenPlayer = onOpenPlayer
    }

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @State private var sections: [MusicHomeSection]?
    @State private var loadError: String?
    @State private var next: MusicRoute?
    @State private var shelf: MusicHomeSection?
    @State private var playingID: String?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let sections {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        if let errorText {
                            Text(errorText).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20)
                        }
                        if sections.isEmpty {
                            ContentUnavailableView("まだ何もありません", systemImage: "music.note.list")
                        }
                        ForEach(sections) { section in
                            MusicShelfView(section: section, playingID: playingID, onOpen: open,
                                           onSeeAll: section.style == .chart ? nil : { shelf = section })
                        }
                    }
                    .padding(.vertical, 12)
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("読み込めません", systemImage: "exclamationmark.triangle")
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
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $next) { MusicPage(route: $0, onOpenPlayer: onOpenPlayer) }
        .navigationDestination(item: $shelf) { MusicShelfPage(section: $0, onOpenPlayer: onOpenPlayer) }
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .task(id: source.id) { await load() }
    }

    private func open(_ item: MusicShelfItem) {
        errorText = nil
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    errorText = "Apple Musicのカタログに見つかりません"
                }
            }
            return
        }
        if let route = MusicItemAction.route(for: item) {
            next = route
            return
        }
        guard playingID == nil else { return }
        playingID = item.id
        Task {
            defer { playingID = nil }
            do {
                try await MusicItemAction.play(item, model: model)
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            sections = try await source.load()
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
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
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
            if model.coordinator.isRecording && showsNowPlayingBar {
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

/// ミュージックのページの検索欄
private struct MusicSearchField: ViewModifier {
    let style: MusicHomeView.SearchStyle
    @Binding var query: String
    @Binding var isPresented: Bool
    @Binding var scope: MusicHomeView.SearchScope

    func body(content: Content) -> some View {
        switch style {
        case .inline:
            content.searchable(text: $query, isPresented: $isPresented,
                               placement: .navigationBarDrawer(displayMode: .always), prompt: "アーティスト、曲、アルバムなど")
        case .tab:
            // ミュージックアプリと同じく、検索欄は上に出し、探している間は「Apple Music」と「ライブラリ」を切り替えられる
            content
                .searchable(text: $query, isPresented: $isPresented,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: "アーティスト、曲、歌詞、その他")
                .searchScopes($scope, activation: .onSearchPresentation) {
                    Text("Apple Music").tag(MusicHomeView.SearchScope.catalog)
                    Text("ライブラリ").tag(MusicHomeView.SearchScope.library)
                }
        case .none:
            content
        }
    }
}

/// 検索をやり直すきっかけ（検索語と、探すところ）
private struct SearchKey: Hashable {
    let term: String
    let scope: MusicHomeView.SearchScope
}

/// ミュージックのタブのいちばん上に並べる、新着・ラジオ・ライブラリのボタン
private struct MusicBrowseButtons: View {
    let onOpen: (MusicBrowseSource) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach([MusicBrowseSource.newMusic, .radio, .library]) { source in
                Button { onOpen(source) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        // 記号ごとに高さが違うので、枠をそろえる（ボタンの高さをそろえる）
                        Image(systemName: source.symbol)
                            .font(.title3)
                            .foregroundStyle(AppleMusicBrandColor.pink)
                            .frame(height: 26, alignment: .leading)
                        Text(source.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

/// ミュージックアプリの色
enum AppleMusicBrandColor {
    static let pink = Color(red: 0.98, green: 0.18, blue: 0.33)
}
