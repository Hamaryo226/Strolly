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
    /// 覚えている分があれば、開いたときにすぐ出す（古ければ裏で読み直す）
    @State private var sections: [MusicHomeSection]? = MusicPageCache.shared.sections(MusicPageCache.homeKey)
    @State private var loadError: String?
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var scope: SearchScope = .catalog
    /// 新着・ラジオ・ライブラリのページ
    @Remembered("browse") private var browsePage: MusicBrowseSource? = nil
    /// 決めた（キーボードの検索を押した・候補を選んだ）検索語。nil なら打っている途中（候補を出す）
    @State private var submitted: String?
    @State private var suggestions: MusicSearchSuggestions?
    @State private var results: MusicSearchResults?
    @State private var category: SearchCategory = .top
    @State private var isSearching = false
    @Remembered("next") private var next: MusicRoute? = nil
    @Remembered("shelf") private var shelf: MusicHomeSection? = nil
    @Remembered("genre") private var genre: MusicGenreTile? = nil
    @State private var playingID: String?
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
                    Button("もう一度") { Task { await load(force: true) } }
                }
                // 上のバーに画面名を出さないので、見出しはここに置く
                .safeAreaInset(edge: .top) { PageHeading("ホーム").padding(.horizontal, 20) }
            } else {
                MusicLoadingShelves(onBrowse: { browsePage = $0 })
            }
        }
        .navigationTitle(searchStyle == .tab ? "検索" : "ホーム")
        // 検索のタブ: 大きい見出しは上のバーの中に出す（.large の縮む見出しにしない）。
        // .large だと、少し送って見出しが縮んだところでアルバムなどを開き、ズームで戻ると、
        // 見出しが大きく戻って送った位置も先頭へ戻ってしまう（iOS 26・27）
        // ホーム: 見出しは中身の先頭に置き、送っても上のバーに画面名を出さない
        .modifier(MusicHomeTitleStyle(isSearchTab: searchStyle == .tab))
        .modifier(MusicSearchField(style: searchStyle, query: $query, isPresented: $isSearchPresented, scope: $scope))
        .onChange(of: focusRequest) { isSearchPresented = true }
        .onSubmit(of: .search) { submit(term) }
        .onChange(of: query) {
            // 決めたあとで語を変えたら、また候補を出す
            if let submitted, submitted != term { self.submitted = nil }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if model.coordinator.isRecording && showsNowPlayingBar {
                    NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 8)
        }
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        .scopedDestination(item: $shelf, "shelf") { MusicShelfPage(section: $0, onOpenPlayer: onOpenPlayer) }
        .scopedDestination(item: $genre, "genre") { MusicGenrePage(genre: $0, onOpenPlayer: onOpenPlayer) }
        .scopedDestination(item: $browsePage, "browse") { MusicGenrePage(source: $0, onOpenPlayer: onOpenPlayer) }
        // タブを開くたびに、古ければ裏で読み直す（覚えている分は出したまま）
        .task { if searchStyle != .tab { await load() } }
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
                MusicItemAction.prefetch(found.top)
                category = SearchCategory.allCases.first { !found.items(in: $0).isEmpty } ?? .top
            } catch {
                if !Task.isCancelled { TopBanner.shared.report(error) }
            }
        }
    }

    // MARK: - ホーム

    private func home(_ sections: [MusicHomeSection]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                PageHeading("ホーム").padding(.horizontal, 20).padding(.bottom, -18)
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
        .refreshable { await load(force: true) }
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
                    MusicZoomButton(key: "top-\(item.id)") { open(item) } label: { MusicResultRow(item: item, playingID: playingID) }
                        .buttonStyle(.plain)
                        // 長押しで、曲・アルバムの操作のリスト
                        .musicItemContextMenu(item)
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
                        MusicZoomButton(key: "result-\(item.id)") { open(item) } label: { MusicResultRow(item: item, playingID: playingID) }
                            .buttonStyle(.plain)
                            // 長押しで、曲・アルバムの操作のリスト
                            .musicItemContextMenu(item)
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
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    TopBanner.shared.error("Apple Musicのカタログに見つかりません")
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
                TopBanner.shared.report(error)
            }
        }
    }

    /// ホームを読む。覚えている分が新しければ読まない（force なら必ず読む）。
    /// 覚えている分を出しているときに読めなかったら、そのまま出しておく（引っ張って読み直したときだけ知らせる）
    private func load(force: Bool = false) async {
        let cache = MusicPageCache.shared
        let key = MusicPageCache.homeKey
        if sections == nil { sections = cache.sections(key) }
        guard force || sections == nil || !cache.isFresh(key) else { return }
        loadError = nil
        do {
            sections = try await cache.load(key) { try await AppleMusicCatalog.shared.homeSections() }
        } catch {
            if sections == nil {
                loadError = PlayerSheet.message(for: error)
            } else if force {
                TopBanner.shared.report(error)
            }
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
    /// 並びの初めの方のアルバム・アーティストのページを先に読んでおく（タップしたとき、すぐ出せるように）。
    /// 呼ぶ側で段ごとに3つまでに絞る。読むのは全部でアルバム12・アーティスト6まで
    static func prefetch(_ items: [MusicShelfItem]) {
        let albums = items.filter { $0.kind == .album }.prefix(12).map(\.id)
        let artists = items.filter { $0.kind == .artist }.prefix(6).map(\.id)
        AppleMusicCatalog.shared.prefetchAlbums(Array(albums))
        AppleMusicCatalog.shared.prefetchArtists(Array(artists))
    }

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
            // いちばん上の横長のカードは、見出しを出さない（カードの上に種類と名前が付く。ミュージックアプリと同じ）
            if section.style != .hero { header }
            switch section.style {
            case .hero:
                hero
            case .chart:
                chart
            case .songs:
                songs
            case .grid:
                grid
            case .large, .shelf:
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: section.style == .large ? 12 : 14) {
                        ForEach(section.items) { item in
                            MusicZoomButton(key: "\(section.id)-\(item.id)", wholeLabel: section.style == .large) {
                                onOpen(item)
                            } label: {
                                if section.style == .large {
                                    MusicLargeCard(item: item, isLoading: playingID == item.id)
                                } else {
                                    MusicCard(item: item, isLoading: playingID == item.id)
                                }
                            }
                            .buttonStyle(.plain)
                            // 長押しで、曲・アルバムの操作のリスト
                            .musicItemContextMenu(item)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 20)
                    // 大きなカードの影が切れないように
                    .padding(.bottom, section.style == .large ? 16 : 0)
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

    /// 画面の幅いっぱいの横長のカードを横に送る。次のカードの端が右に少し見える
    private var hero: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(section.items) { item in
                    MusicZoomButton(key: "\(section.id)-\(item.id)", wholeLabel: true) { onOpen(item) } label: {
                        MusicHeroCard(item: item, isLoading: playingID == item.id)
                    }
                        .buttonStyle(.plain)
                        // 長押しで、曲・アルバムの操作のリスト
                        .musicItemContextMenu(item)
                        // 広い画面（iPhone Duo の内側など）では、2枚ずつ見せる
                        .containerRelativeFrame(.horizontal) { width, _ in width > 600 ? (width - 52 - 12) / 2 : width - 52 }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }

    /// 順位なしの曲の一覧（4曲ずつの列を横に送る。新着の「ベストニューソング」と同じ）。
    /// 区切りの線は曲名の左から。再生中の曲は2行目に「再生中」
    private var songs: some View {
        let items = section.items
        let columns = stride(from: 0, to: items.count, by: 4).map { Array(items[$0..<min($0 + 4, items.count)]) }
        let now = model.coordinator.nowPlaying
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(columns.indices, id: \.self) { column in
                    VStack(spacing: 0) {
                        ForEach(columns[column]) { item in
                            let isCurrent = now?.isSameSong(id: item.id, title: item.title, artist: item.subtitle) == true
                            MusicZoomButton(key: "\(section.id)-\(item.id)") { onOpen(item) } label: {
                                HStack(spacing: 12) {
                                    MusicArtwork(artwork: item.artwork, size: 48)
                                        .overlay {
                                            if isCurrent {
                                                Color.black.opacity(0.45)
                                                NowPlayingIndicator(isPlaying: now?.isPlaying == true, color: .white, height: 13)
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).lineLimit(1)
                                        NowPlayingText.subtitle(item.subtitle, isCurrent: isCurrent,
                                                                isPlaying: now?.isPlaying == true, color: .accentColor)
                                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    if playingID == item.id { ProgressView().controlSize(.small) }
                                }
                                .frame(height: 60)
                                .overlay(alignment: .bottom) {
                                    if item.id != columns[column].last?.id {
                                        Divider().padding(.leading, 60)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // 長押しで、曲・アルバムの操作のリスト
                            .musicItemContextMenu(item)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in Self.songColumnWidth(width) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }

    /// 曲の列の幅。広い画面（iPhone Duo の内側など）では2列ずつ見せる
    static func songColumnWidth(_ width: CGFloat) -> CGFloat {
        width > 600 ? (width - 60 - 16) / 2 : width - 60
    }

    /// ジャケットを2段に並べて横に送る（新着の「最新リリース」と同じ）
    private var grid: some View {
        let items = section.items
        let columns = stride(from: 0, to: items.count, by: 2).map { Array(items[$0..<min($0 + 2, items.count)]) }
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(columns.indices, id: \.self) { column in
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(columns[column]) { item in
                            MusicZoomButton(key: "\(section.id)-\(item.id)") { onOpen(item) } label: {
                                MusicCard(item: item, isLoading: playingID == item.id)
                            }
                                .buttonStyle(.plain)
                                // 長押しで、曲・アルバムの操作のリスト
                                .musicItemContextMenu(item)
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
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
                            let isLastInColumn = item.id == columns[column].last?.element.id
                            MusicZoomButton(key: "\(section.id)-\(item.id)") { onOpen(item) } label: {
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
                                // 区切りの線は順位の左から（ミュージックアプリと同じ）
                                .overlay(alignment: .bottom) {
                                    if !isLastInColumn {
                                        Divider().padding(.leading, 60)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // 長押しで、曲・アルバムの操作のリスト
                            .musicItemContextMenu(item)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in Self.songColumnWidth(width) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

/// 「新着」のいちばん上の横長のカード（ミュージックアプリと同じ）:
/// 上に見出し（「ニューシングル」「更新プレイリスト」）・名前・作った人、その下に角の丸い横長の大きな絵。
/// 絵は Apple Music の横長の特集の絵（なければ正方形のジャケットを横長に切り抜く）。
/// 絵の下の方を暗くして、紹介文を白で重ねる。アルバムで特集の絵があるときは、右下に小さくジャケットも。
/// 空間オーディオがあれば、左上に「ドルビーアトモスの空間オーディオ」
struct MusicHeroCard: View {
    let item: MusicShelfItem
    var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.heroLabel ?? item.kindLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(item.title)
                .font(.title3)
                .lineLimit(1)
            Text(item.subtitle ?? " ")
                .font(.title3)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.bottom, 8)
            Color.clear
                .aspectRatio(1.5, contentMode: .fit)
                .overlay { picture }
                .overlay(alignment: .bottom) { caption }
                .overlay(alignment: .topLeading) {
                    if item.isSpatial == true { spatialBadge }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                }
                .overlay {
                    if isLoading { ProgressView().padding(10).background(.ultraThinMaterial, in: Circle()) }
                }
        }
        .contentShape(Rectangle())
    }

    private var squareArtwork: some View {
        GeometryReader { proxy in
            if let artwork = item.artwork {
                ArtworkImage(artwork, width: proxy.size.width, height: proxy.size.width)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            } else {
                Color.secondary.opacity(0.2)
            }
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let url = item.wideArtworkURL {
            SizedArtworkImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else if case .failure = phase {
                    squareArtwork
                } else {
                    ArtworkSkeleton(base: .secondary.opacity(0.15))
                }
            }
        } else {
            squareArtwork
        }
    }

    /// 絵の下の紹介文（と、特集の絵のあるアルバムでは小さなジャケット）
    @ViewBuilder
    private var caption: some View {
        let showsCover = item.kind == .album && item.wideArtworkURL != nil && item.artwork != nil
        if item.note != nil || showsCover {
            HStack(alignment: .bottom, spacing: 12) {
                Text(item.note ?? "")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsCover, let artwork = item.artwork {
                    ArtworkImage(artwork, width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 40)
            .padding(.bottom, 14)
            .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
        }
    }

    private var spatialBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.wave.2.fill")
                .font(.title3)
            Text("ドルビーアトモスの\n空間オーディオ")
                .font(.caption2.weight(.medium))
                .lineSpacing(-1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(10)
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

/// 「あなたへのピックアップ」の縦長の大きなカード（ミュージックアプリと同じ）。
/// 正方形のジャケットを上いっぱいに置き、その下はジャケットの色でつなげて境目を見せない。
/// 下に、種類（プレイリストは「あなたにおすすめ」）と紹介文（ミックスなら入っているアーティスト）を重ねる
struct MusicLargeCard: View {
    let item: MusicShelfItem
    var isLoading = false
    // ミュージックアプリと同じ大きさ（iPhone 17 で 231×308pt。縦横比 3:4）
    static let width: CGFloat = 231
    static let height: CGFloat = 308

    private var background: Color { item.artwork?.backgroundColor.map { Color(cgColor: $0) } ?? Color(white: 0.2) }
    private var primary: Color { item.artwork?.primaryTextColor.map { Color(cgColor: $0) } ?? .white }
    /// 種類の文字は、ジャケットの色から取ったいちばん明るい差し色（ミュージックアプリと同じく、本文より目立たせない）
    private var accent: Color {
        (item.artwork?.tertiaryTextColor ?? item.artwork?.secondaryTextColor).map { Color(cgColor: $0) } ?? .white.opacity(0.75)
    }

    private var label: String {
        if let heroLabel = item.heroLabel { return heroLabel }
        return item.kind == .playlist ? "あなたにおすすめ" : item.kindLabel
    }

    var body: some View {
        ZStack(alignment: .top) {
            background
            Group {
                if let artwork = item.artwork {
                    ArtworkImage(artwork, width: Self.width, height: Self.width)
                } else {
                    Color.secondary.opacity(0.2)
                }
            }
            .frame(width: Self.width, height: Self.width)
            // ジャケットの下の端を、カードの色へなめらかに溶かす
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [background.opacity(0), background], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.width * 0.32)
            }
            .overlay {
                if isLoading { ProgressView().padding(10).background(.ultraThinMaterial, in: Circle()) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Spacer(minLength: 0)
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                if let note = item.note {
                    Text(note)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(primary)
                        .lineLimit(3)
                } else {
                    Text(item.title)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(primary)
                        .lineLimit(2)
                    // アルバムはアーティストを出す。プレイリスト・ステーションは作った人（「〇〇さんの Apple Music」）を出さない
                    if item.kind == .album, let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(primary.opacity(0.8))
                            .lineLimit(1)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// 検索の結果の1行（ジャケット・名前・「種類 · 作った人」）
struct MusicResultRow: View {
    let item: MusicShelfItem
    let playingID: String?
    /// 2行目に種類（「曲 · 」など）を付けるか
    var showsKind = true

    @Environment(AppModel.self) private var model

    var body: some View {
        let now = model.coordinator.nowPlaying
        let isCurrent = item.kind == .song && now?.isSameSong(id: item.id, title: item.title, artist: item.subtitle) == true
        HStack(spacing: 12) {
            MusicArtwork(artwork: item.artwork, size: 52, circle: item.kind == .artist)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                NowPlayingText.subtitle(showsKind ? item.searchSubtitle : item.subtitle, isCurrent: isCurrent, isPlaying: now?.isPlaying == true,
                                        color: .accentColor)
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

    @State private var tiles: [MusicGenreTile]? = AppleMusicCatalog.shared.cachedGenreTiles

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
    @Remembered("next") private var next: MusicRoute? = nil
    @State private var playingID: String?

    var body: some View {
        GeometryReader { proxy in
            // 2列（広い画面では、1枚が160pt前後になるよう列を増やす）
            let count = max(2, Int((proxy.size.width - 20 * 2 + 14) / (160 + 14)))
            let size = (proxy.size.width - 20 * 2 - 14 * CGFloat(count - 1)) / CGFloat(count)
            if section.style == .songs || section.style == .chart {
                // 曲は1曲ずつの行で並べる（ミュージックアプリの「ベストニューソング」の「すべて表示」と同じ）
                List(section.items) { item in
                    MusicZoomButton(key: "row-\(item.id)") { open(item) } label: {
                        MusicResultRow(item: item, playingID: playingID, showsKind: false)
                    }
                        .buttonStyle(.plain)
                        // 長押しで、曲・アルバムの操作のリスト
                        .musicItemContextMenu(item)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 64 }
                }
                .listStyle(.plain)
            } else {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 14), count: count), alignment: .leading,
                          spacing: 20) {
                    ForEach(section.items) { item in
                        MusicZoomButton(key: "grid-\(item.id)") { open(item) } label: {
                            MusicCard(item: item, isLoading: playingID == item.id, size: size)
                        }
                            .buttonStyle(.plain)
                            // 長押しで、曲・アルバムの操作のリスト
                            .musicItemContextMenu(item)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: model.coordinator.nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private func open(_ item: MusicShelfItem) {
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    TopBanner.shared.error("Apple Musicのカタログに見つかりません")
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
                TopBanner.shared.report(error)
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
        _sections = State(initialValue: MusicPageCache.shared.sections(source.id))
    }

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @State private var sections: [MusicHomeSection]?
    @State private var loadError: String?
    @Remembered("next") private var next: MusicRoute? = nil
    @Remembered("shelf") private var shelf: MusicHomeSection? = nil
    @State private var playingID: String?

    var body: some View {
        Group {
            if let sections {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        if sections.isEmpty {
                            ContentUnavailableView("まだ何もありません", systemImage: "music.note.list")
                        }
                        ForEach(sections) { section in
                            MusicShelfView(section: section, playingID: playingID, onOpen: open,
                                           onSeeAll: { shelf = section })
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
                MusicLoadingShelves()
            }
        }
        .navigationTitle(source.title)
        // 大きい見出しを縮む見出しにしない（ホームと同じ理由。`MusicHomeView`）
        .toolbarTitleDisplayMode(.inlineLarge)
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        .scopedDestination(item: $shelf, "shelf") { MusicShelfPage(section: $0, onOpenPlayer: onOpenPlayer) }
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
        if MusicItemAction.needsCatalogMatch(item) {
            guard playingID == nil else { return }
            playingID = item.id
            Task {
                defer { playingID = nil }
                if let route = await MusicItemAction.catalogRoute(for: item) {
                    next = route
                } else {
                    TopBanner.shared.error("Apple Musicのカタログに見つかりません")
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
                TopBanner.shared.report(error)
            }
        }
    }

    /// 覚えている分を出したまま、古ければ読み直す（ライブラリは変わりやすいので毎回）
    private func load() async {
        let cache = MusicPageCache.shared
        if sections == nil { sections = cache.sections(source.id) }
        guard sections == nil || source == .library || !cache.isFresh(source.id) else { return }
        loadError = nil
        do {
            let source = source
            sections = try await cache.load(source.id) { try await source.load() }
        } catch {
            if sections == nil { loadError = PlayerSheet.message(for: error) }
        }
    }
}

/// プレイリストのページ。見た目はミュージックアプリのプレイリストの画面に合わせる:
/// - ジャケットを画面の幅いっぱいに、状態バーの裏まで敷き、下の方はジャケットの色を暗くした背景へ溶かす
/// - 溶けた所に、真ん中揃えで名前（太字）・作った人・更新した日
/// - シャッフル（丸）・白い大きな「再生」・ライブラリに追加（丸）のボタン
/// - 説明（3行まで。「さらに表示」で全部）
/// - 曲の一覧（ジャケット・曲名・アーティスト・「…」。区切りの線は曲名の左から）。下に曲数と長さ
struct PlaylistPage: View {
    let playlistID: String
    var onOpenPlayer: () -> Void = {}

    init(playlistID: String, onOpenPlayer: @escaping () -> Void = {}) {
        self.playlistID = playlistID
        self.onOpenPlayer = onOpenPlayer
        // 先に読んであれば、読み込み中を出さずにすぐ出す
        _page = State(initialValue: AppleMusicCatalog.shared.cachedPlaylistPage(id: playlistID))
        _artists = State(initialValue: AppleMusicCatalog.shared.cachedPlaylistArtists(id: playlistID) ?? [])
    }

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// ページの大きさ（広い画面で横向きなら、上のジャケットをさらに低くする）
    @State private var pageSize: CGSize = .zero
    @State private var page: MusicPlaylistPage?
    @State private var loadError: String?
    @State private var playingID: String?
    @State private var showsTitle = false
    @State private var expandsDescription = false
    @State private var added = false
    /// 曲の「…」のメニューの操作
    @State private var trackActions = TrackActions()
    /// 入っている曲のアーティスト（いちばん下に並べる）
    @State private var artists: [MusicShelfItem]
    /// アーティストを押して移るページ
    @Remembered("next") private var next: MusicRoute? = nil

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }

    /// 背景（ジャケットの色を、白い文字が読めるよう暗くしたもの）
    private var background: Color {
        Self.darkened(page?.artwork?.backgroundColor)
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
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        .background(background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        // 上のバー（記号・状態バー）だけを暗い見た目にする。アプリ全体を暗くする preferredColorScheme は使わない
        // （開くたびにアプリ全体の見た目が切り替わり、後ろのページが組み直されて下へずれる。戻ったあとも暗いまま残る）
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(showsTitle ? (page?.name ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .hiddenNavigationBarBackground()
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        .task(id: playlistID) {
            await load()
            let found = await AppleMusicCatalog.shared.playlistArtists(id: playlistID)
            if found != artists {
                withAnimation(.easeOut(duration: 0.25)) { artists = found }
                MusicItemAction.prefetch(Array(found.prefix(3)))
            }
            // 曲の「…」のメニューに出す、お気に入りとライブラリのプレイリストを読んでおく
            if let page { await trackActions.load(trackIDs: page.tracks.map(\.id)) }
        }
        .trackActionsPresentation(trackActions)
    }

    private func content(_ page: MusicPlaylistPage) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                header(page)
                    // 名前が上へ隠れたら、上のバーに名前を出す
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 160 } action: { hidden in
                        withAnimation(.easeInOut(duration: 0.2)) { showsTitle = hidden }
                    }
                if let description = page.description {
                    descriptionView(description)
                }
                Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5)
                    .padding(.leading, 20)
                    .padding(.top, 14)
                LazyVStack(spacing: 0) {
                    ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
                        row(track, index: index, isLast: index == page.tracks.count - 1)
                    }
                }
                Text("\(page.tracks.count)曲、\(page.durationMs / 60_000)分")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                if !artists.isEmpty {
                    artistsShelf
                }
            }
        }
        // ジャケットを状態バーの裏まで敷く
        .ignoresSafeArea(edges: .top)
    }

    /// 上のジャケットの横と縦の比。ふつうは正方形。広い画面では横長に切り抜き、横向き（iPhone Duo を開いて横にしたとき）はさらに低く
    private var headerAspect: CGFloat {
        guard horizontalSizeClass == .regular else { return 1 }
        return pageSize.width > pageSize.height ? 2.4 : 1.6
    }

    /// 上の部分。ジャケットを幅いっぱいに敷き、下の方を背景の色へ溶かして、その上に名前などを置く。
    /// 広い画面（iPhone Duo の内側など）では、正方形だと画面の大半を埋めるので、横長に切り抜いて低くする
    private func header(_ page: MusicPlaylistPage) -> some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(headerAspect, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        if let artwork = page.artwork {
                            ArtworkImage(artwork, width: proxy.size.width, height: proxy.size.width)
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        } else {
                            LinearGradient(colors: [AppleMusicBrandColor.pink, background], startPoint: .top, endPoint: .bottom)
                        }
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(stops: [.init(color: background.opacity(0), location: 0.5),
                                           .init(color: background.opacity(0.75), location: 0.82),
                                           .init(color: background, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 3) {
                        Text(page.name)
                            .font(.title2.bold())
                        if let curator = page.curator {
                            Text(curator)
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        if let updated = page.updatedAt {
                            Text("アップデート: \(Self.relative(updated))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.top, 2)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
                }
            buttons(page)
                .padding(.top, 18)
        }
        .foregroundStyle(.white)
    }

    private func buttons(_ page: MusicPlaylistPage) -> some View {
        HStack(spacing: 18) {
            Button { play(page, from: 0, shuffle: true) } label: {
                Image(systemName: "shuffle")
                    .font(.title3.weight(.semibold))
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel("シャッフル再生")
            Button { play(page, from: 0, shuffle: false) } label: {
                Label("再生", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(width: 180, height: 54)
                    .background(.white, in: Capsule())
            }
            if page.canAddToLibrary {
                Button { add(page) } label: {
                    Image(systemName: added ? "checkmark" : "plus")
                        .font(.title3.weight(.semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 54, height: 54)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .disabled(added)
                .accessibilityLabel(added ? "ライブラリに追加済み" : "ライブラリに追加")
            } else {
                Color.clear.frame(width: 54, height: 54)
            }
        }
        .buttonStyle(.plain)
        // 曲をタップして鳴らし始めている間も、ボタンは薄くしない（その曲の行にだけ読み込み中を出す）
        .disabled(page.tracks.isEmpty)
    }

    /// いちばん下の、入っている曲のアーティストの並び（多く入っている順。押すとアーティストのページへ）。
    /// ミュージックアプリと同じく、少し暗い帯の上に丸い写真を横に並べる
    private var artistsShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("このプレイリストのアーティスト")
                .font(.title2.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artists) { artist in
                        Button { next = MusicItemAction.route(for: artist) } label: {
                            MusicCard(item: artist, size: 130)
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
        .foregroundStyle(.white)
        .padding(.top, 28)
        .padding(.bottom, 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.18))
        .transition(.opacity)
    }

    /// 説明（3行まで。「さらに表示」で全部）
    private func descriptionView(_ text: String) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.3)) { expandsDescription.toggle() }
        } label: {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(expandsDescription ? nil : 2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomTrailing) {
                    if !expandsDescription, text.count > 60 {
                        Text("さらに表示")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.leading, 48)
                            .background(LinearGradient(colors: [background.opacity(0), background, background, background],
                                                       startPoint: .leading, endPoint: .trailing))
                    }
                }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    /// 曲の「…」と長押しのリストの中身（ミュージックアプリと同じ中身。いちばん下に、この曲から再生）
    @ViewBuilder
    private func trackMenuItems(_ track: MusicShelfItem, index: Int) -> some View {
        TrackMenuItems(trackID: track.id, shareURL: MusicLinks.trackURL(track.id), actions: trackActions,
                       share: MusicShareItem(kind: .song, title: track.title, subtitle: track.subtitle,
                                             artworkURL: track.artwork?.url(width: 1200, height: 1200),
                                             url: MusicLinks.trackURL(track.id), trackID: track.id)) {
            Button("この曲から再生", systemImage: "play") { if let page { play(page, from: index, shuffle: false) } }
        }
    }

    private func row(_ track: MusicShelfItem, index: Int, isLast: Bool) -> some View {
        let isCurrent = nowPlaying?.isSameSong(id: track.id, title: track.title, artist: track.subtitle) == true
        // 行は押している間だけ薄く光る（`TrackRowButtonStyle`）。「…」は行の上に重ねる
        return ZStack(alignment: .trailing) {
            Button { if let page { play(page, from: index, shuffle: false) } } label: {
                HStack(spacing: 14) {
                    MusicArtwork(artwork: track.artwork, size: 48)
                        .overlay {
                            if playingID == track.id {
                                ProgressView().controlSize(.mini)
                            } else if isCurrent {
                                Color.black.opacity(0.45)
                                NowPlayingIndicator(isPlaying: nowPlaying?.isPlaying == true, color: .white, height: 13)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.body)
                                .lineLimit(1)
                            if track.subtitle != nil {
                                NowPlayingText.subtitle(track.subtitle, isCurrent: isCurrent,
                                                        isPlaying: nowPlaying?.isPlaying == true, color: .white)
                                    .font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                        }
                        // 「…」の分を空ける
                        Spacer(minLength: 44)
                    }
                    .frame(maxHeight: .infinity)
                    // 区切りの線は曲名の左から（ミュージックアプリと同じ）
                    .overlay(alignment: .bottom) {
                        if !isLast { Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5) }
                    }
                }
                .foregroundStyle(.white)
                .frame(height: 64)
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(TrackRowButtonStyle())
            // 長押しでも、「…」と同じリスト
            .contextMenu { trackMenuItems(track, index: index) }
            .accessibilityHint("プレイリストのこの曲から再生")
            Menu {
                // ミュージックアプリと同じ中身。いちばん下に、この曲から再生
                trackMenuItems(track, index: index)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            // メニューの記号は白（ミュージックアプリと同じ。ページの色にしない）
            .tint(.white)
            .accessibilityLabel("その他")
            .padding(.trailing, 8)
        }
    }

    private func play(_ page: MusicPlaylistPage, from index: Int, shuffle: Bool) {
        guard playingID == nil, page.tracks.indices.contains(index) else { return }
        playingID = page.tracks[index].id
        Task {
            defer { playingID = nil }
            do {
                try await model.playPlaylist(id: page.id, from: index, shuffle: shuffle)
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    private func add(_ page: MusicPlaylistPage) {
        Task {
            do {
                try await AppleMusicCatalog.shared.addPlaylistToLibrary(id: page.id)
                withAnimation { added = true }
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            page = try await AppleMusicCatalog.shared.playlistPage(id: playlistID)
        } catch {
            if page == nil { loadError = PlayerSheet.message(for: error) }
        }
    }

    /// ジャケットの色を、白い文字が読めるよう暗くする（色味は残す）
    static func darkened(_ color: CGColor?) -> Color {
        guard let color else { return Color(white: 0.12) }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(cgColor: color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation * 1.05, 0.85), brightness: min(max(brightness * 0.4, 0.12), 0.32))
    }

    /// 「1週間前」のような書き方
    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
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
        // `MusicZoomButton` の中なら、押したときにここからページが広がる
        .musicZoomSource(cornerRadius: circle ? size / 2 : (size > 100 ? 8 : 5))
    }
}

/// ミュージックのページの検索欄
private struct MusicHomeTitleStyle: ViewModifier {
    let isSearchTab: Bool

    func body(content: Content) -> some View {
        if isSearchTab {
            content.toolbarTitleDisplayMode(.inlineLarge)
        } else {
            content.hidesBarTitle()
        }
    }
}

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

/// 読み込み中のホーム・段のページ。くるくるではなく、段の形（見出しとジャケットの枠）を薄く出しておき、読めたら差し替える
struct MusicLoadingShelves: View {
    /// ホームでは、新着・ラジオ・ライブラリのボタンは読み込みを待たずに使えるようにしておく
    var onBrowse: ((MusicBrowseSource) -> Void)?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if let onBrowse {
                    PageHeading("ホーム").padding(.horizontal, 20).padding(.bottom, -18)
                    MusicBrowseButtons(onOpen: onBrowse)
                }
                ForEach(0..<3, id: \.self) { row in
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.quaternary)
                            .frame(width: row == 0 ? 140 : 180, height: 20)
                            .padding(.horizontal, 20)
                        HStack(spacing: 12) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 6) {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(.quaternary)
                                        .frame(width: 160, height: 160)
                                    RoundedRectangle(cornerRadius: 3).fill(.quaternary).frame(width: 110, height: 12)
                                    RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6)).frame(width: 80, height: 12)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    // 枠だけなので、VoiceOver では「読み込み中」とだけ読む
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("読み込み中")
                    .accessibilityHidden(row > 0)
                }
            }
            .padding(.vertical, 12)
        }
        .scrollDisabled(true)
    }
}
