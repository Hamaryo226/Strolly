import SwiftUI

enum MusicSearchScope: String, CaseIterable, Codable, Sendable {
    case catalog, library

    var title: String {
        switch self {
        case .catalog: "Apple Music"
        case .library: "ライブラリ"
        }
    }

    var other: Self { self == .catalog ? .library : .catalog }
}

/// 検索欄を画面上部に残し、入力後の検索条件はナビゲーションバーのメニューにまとめる。
struct MusicWorkspaceSearch: View {
    let cache: MusicWorkspaceSearchCache
    let playingID: String?
    let isVisible: Bool
    let canFocusOnEntry: Bool
    let onClose: () -> Void
    let onOpen: (MusicShelfItem, String) -> Void
    let onGenre: (MusicGenreTile) -> Void

    @Binding private var isPresented: Bool
    @Environment(\.isAppPageActive) private var active
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var focusOnEntry = true
    @State private var query = ""
    @State private var scope: MusicSearchScope
    @State private var category = SearchCategory.top
    @State private var response: (request: Request, outcome: Outcome)?
    @State private var suggestions: (query: Query, terms: [MusicSearchSuggestions.Term])?
    @State private var retry = 0
    @State private var resultDebounce = MusicSearchDebounce()
    @State private var submittedQuery: Query?
    @State private var genres: [MusicGenreTile]?
    @State private var genresFailed = false
    @State private var genreRetry = 0
    @State private var showsAllHistory = false
    @AppStorage("musicRecentSearches") private var historyStore = ""

    init(initialScope: MusicSearchScope, cache: MusicWorkspaceSearchCache, playingID: String?,
         isPresented: Binding<Bool>, isVisible: Bool, canFocusOnEntry: Bool, onClose: @escaping () -> Void,
         onOpen: @escaping (MusicShelfItem, String) -> Void, onGenre: @escaping (MusicGenreTile) -> Void) {
        _scope = State(initialValue: initialScope)
        _isPresented = isPresented
        self.cache = cache
        self.playingID = playingID
        self.isVisible = isVisible
        self.canFocusOnEntry = canFocusOnEntry
        self.onClose = onClose
        self.onOpen = onOpen
        self.onGenre = onGenre
    }

    private typealias Query = MusicWorkspaceSearchCache.Query

    private struct Request: Hashable {
        let query: Query
        let retry: Int
    }

    private enum Outcome {
        case results(MusicWorkspaceSearchResults)
        case failed(String)
    }

    private let historyPreviewCount = 4
    private static let topAnchor = "music.search.top"

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var input: MusicWorkspaceSearchCache.Input { .init(term: term, scope: scope) }
    private var canLoad: Bool { active && isPresented && isVisible && scenePhase == .active }
    private var searchQuery: Query? { searchQuery(for: input) }

    private func searchQuery(for input: MusicWorkspaceSearchCache.Input) -> Query? {
        guard !input.term.isEmpty else { return nil }
        let revision = input.scope == .library ? MusicLibrarySync.shared.revision : nil
        return Query(input: input, libraryRevision: revision)
    }
    private var request: Request? { searchQuery.map { Request(query: $0, retry: retry) } }
    private var currentOutcome: Outcome? {
        guard let request else { return nil }
        if let response, response.request == request { return response.outcome }
        if let cached = cache.result(for: request.query) { return .results(cached) }
        // 同じ入力を同期で調べ直す間は、前の結果とスクロール位置を保つ。
        if let response, response.request.query.input == request.query.input,
           case .results = response.outcome { return response.outcome }
        return nil
    }
    private var matchingSuggestions: [MusicSearchSuggestions.Term] {
        guard let searchQuery, searchQuery.input.scope == .catalog else { return [] }
        let terms = suggestions?.query == searchQuery ? suggestions?.terms : cache.terms(for: searchQuery)
        guard let terms else { return [] }
        guard !focused, case .results(let found) = currentOutcome else { return terms }
        return terms.filter { !found.featuredTitles.contains(MusicSearchHistoryEntry.normalized($0.searchTerm)) }
    }
    private var history: [MusicSearchHistoryEntry] { MusicSearchHistoryEntry.read(historyStore) }
    private var scopedHistory: [MusicSearchHistoryEntry] { history.filter { $0.scope == scope } }

    var body: some View {
        let running = canLoad ? request : nil
        let suggesting = running?.query.input.scope == .catalog ? running?.query : nil
        let loadsGenres = canLoad && term.isEmpty && scope == .catalog
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        Color.clear.frame(height: 0).id(Self.topAnchor).accessibilityHidden(true)
                        if term.isEmpty { landing }
                        else { matchingContent }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 840)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("music.search.scroll")
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: input) { _, input in
                    if input.term.isEmpty { cache.cancelPendingSearches() }
                    if response?.request.query.input != input { response = nil }
                    if suggestions?.query.input != input { suggestions = nil }
                    if submittedQuery?.input != input { submittedQuery = nil }
                    proxy.scrollTo(Self.topAnchor, anchor: .top)
                }
                .onChange(of: category) { proxy.scrollTo(Self.topAnchor, anchor: .top) }
                .onChange(of: scope) {
                    showsAllHistory = false
                    if scope == .library { cache.cancelPendingSuggestions() }
                }
            }
        }
        .toolbar {
            if !term.isEmpty {
                ToolbarItem(placement: .principal) { searchOptions }
            }
        }
        .task(id: running) { if let running { await loadResults(running) } }
        .task(id: suggesting) { if let suggesting { await loadSuggestions(suggesting) } }
        .task(id: loadsGenres ? genreRetry : nil) { if loadsGenres { await loadGenres() } }
        .onChange(of: canLoad) { if !canLoad { cache.cancelPendingSearches() } }
        .onDisappear { cache.cancelPendingSearches() }
        .onChange(of: active) { if !active { focused = false } }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("曲・アーティスト・アルバム", text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("music.search.field")
                        .onSubmit { submit(term) }
                        .task(id: canFocusOnEntry) {
                            if canFocusOnEntry, focusOnEntry, active {
                                focusOnEntry = false
                                focused = true
                            }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            category = .top
                            focused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("検索語を消す")
                        .accessibilityIdentifier("music.search.clear")
                    }
                }
                .font(.body)
                .padding(.leading, 12)
                .padding(.trailing, query.isEmpty ? 12 : 0)
                .frame(minHeight: 44)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))

                Button {
                    focused = false
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(Color(uiColor: .tertiarySystemFill), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("検索を閉じる")
                .accessibilityIdentifier("music.search.close")
            }

            if term.isEmpty {
                scopePicker
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("music.search.scope")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 5)
        .padding(.bottom, 8)
        .frame(maxWidth: 840)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var scopePicker: some View {
        Picker("検索先", selection: Binding(get: { scope }, set: selectScope)) {
            ForEach(MusicSearchScope.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }

    private var searchOptions: some View {
        let categories = resultCategories
        let selection = categories.contains(category) ? category : .top
        let title = "\(scope.title) · \(searchTitle(selection))"
        return Menu {
            Section("検索先") { scopePicker.pickerStyle(.inline) }
            if !categories.isEmpty {
                Section("結果の種類") {
                    Picker("結果の種類", selection: Binding(get: { selection }, set: { category = $0 })) {
                        ForEach([SearchCategory.top] + categories, id: \.self) { filter in
                            Text(searchTitle(filter)).tag(filter)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .accessibilityLabel("検索条件")
        .accessibilityValue(title)
        .accessibilityIdentifier("music.search.options")
    }

    private var resultCategories: [SearchCategory] {
        guard case .results(let found) = currentOutcome else { return [] }
        return found.categories
    }

    private func searchTitle(_ filter: SearchCategory) -> String {
        filter == .top ? "すべて" : filter.title
    }

    @ViewBuilder
    private var landing: some View {
        let entries = scopedHistory
        if !entries.isEmpty { recent(entries) }
        if scope == .catalog { genreSection }
        else if entries.isEmpty {
            ContentUnavailableView("ライブラリを検索", systemImage: "music.note.list",
                                   description: Text("曲名、アーティスト名、アルバム名を入力"))
        }
    }

    private func recent(_ scopedEntries: [MusicSearchHistoryEntry]) -> some View {
        let entries = showsAllHistory ? scopedEntries : Array(scopedEntries.prefix(historyPreviewCount))
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                heading("最近の検索")
                Spacer()
                Menu {
                    Button("この検索先の履歴を消去", systemImage: "trash", role: .destructive) {
                        saveHistory(history.filter { $0.scope != scope })
                        showsAllHistory = false
                    }
                    .accessibilityIdentifier("music.search.history.clear")
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("検索履歴の操作")
                .accessibilityIdentifier("music.search.history.actions")
            }
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    HStack(spacing: 0) {
                        queryRow(entry.term, symbol: "clock") { submit(entry.term) }
                            .accessibilityIdentifier("music.search.history.term")
                        Button {
                            saveHistory(history.filter { $0.id != entry.id })
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(entry.term)を履歴から削除")
                        .accessibilityIdentifier("music.search.history.remove")
                    }
                    if entry.id != entries.last?.id { Divider().padding(.leading, 44) }
                }
            }
            .padding(.horizontal, 4)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))

            if scopedEntries.count > historyPreviewCount {
                Button(showsAllHistory ? "折りたたむ" : "履歴をすべて表示") { showsAllHistory.toggle() }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("music.search.history.expand")
            }
        }
    }

    @ViewBuilder
    private var genreSection: some View {
        if let genres, !genres.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading("ジャンルから探す")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(genres) { genre in
                        Button {
                            focused = false
                            onGenre(genre)
                        } label: {
                            HStack(spacing: 8) {
                                Text(genre.name).font(.subheadline.weight(.semibold))
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppleMusicBrandColor.pink)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .frame(minHeight: 58)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("music.search.genre.\(genre.id)")
                    }
                }
            }
        } else if genresFailed {
            Button("ジャンルを再読み込み", systemImage: "arrow.clockwise") { genreRetry += 1 }
                .frame(minHeight: 44)
        } else if genres == nil {
            SearchDelayedProgress(running: canLoad)
        }
    }

    @ViewBuilder
    private var matchingContent: some View {
        let terms = matchingSuggestions
        if focused, !terms.isEmpty { suggestionRows(terms) }
        switch currentOutcome {
        case .results(let found) where !found.isEmpty:
            resultContent(found)
        case .results:
            ContentUnavailableView {
                Label("「\(term)」が見つかりません", systemImage: "magnifyingglass")
            } actions: {
                Button("\(scope.other.title)で検索") {
                    selectScope(scope.other)
                    focused = false
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("music.search.otherScope")
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("検索できませんでした", systemImage: "exclamationmark.circle")
            } description: {
                Text(message)
            } actions: {
                Button("再試行", action: retrySearch)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("music.search.retry")
            }
        case nil:
            SearchDelayedProgress(running: canLoad)
                .id(request)
        }
        if !focused, !terms.isEmpty { suggestionRows(terms) }
    }

    private func suggestionRows(_ terms: [MusicSearchSuggestions.Term]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("検索候補")
            VStack(spacing: 0) {
                ForEach(terms.prefix(focused ? 2 : 3)) { suggestion in
                    queryRow(suggestion.displayTerm, symbol: "magnifyingglass") { submit(suggestion.searchTerm) }
                        .accessibilityIdentifier("music.search.suggestion")
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        }
    }

    private func queryRow(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                Text(title).font(.subheadline).lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func resultContent(_ found: MusicWorkspaceSearchResults) -> some View {
        if let selection = found.groups[category] {
            resultRows(selection.items)
        } else {
            if let featured = found.featured {
                VStack(alignment: .leading, spacing: 8) {
                    heading("トップ結果")
                    resultRow(featured, featured: true)
                        .padding(.horizontal, 12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                }
            }
            ForEach(found.categories, id: \.self) { group in
                if let items = found.groups[group], !items.preview.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            heading(group.title)
                            Spacer()
                            if items.items.count > 3 {
                                Button("すべて表示") { category = group }
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44)
                                    .accessibilityLabel("\(group.title)をすべて表示")
                            }
                        }
                        resultRows(items.preview)
                    }
                }
            }
        }
    }

    private func resultRows(_ items: [MusicShelfItem]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                resultRow(item)
                if item.id != items.last?.id { Divider().padding(.leading, 60) }
            }
        }
    }

    private func resultRow(_ item: MusicShelfItem, featured: Bool = false) -> some View {
        let size: CGFloat = featured ? 60 : 48
        return MusicZoomButton(key: "workspace-search-\(item.kind)-\(item.id)") { sourceID in
            remember(term)
            focused = false
            onOpen(item, sourceID)
        } label: {
            HStack(spacing: 12) {
                MusicArtwork(artwork: item.artwork, size: size, circle: item.kind == .artist,
                             artworkURL: item.wideArtworkURL, cornerRadius: 8, releasesWhenHidden: true)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.body.weight(featured ? .semibold : .medium)).lineLimit(2)
                    Text(item.searchSubtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                if playingID == item.id {
                    ProgressView().accessibilityHidden(true)
                } else {
                    Image(systemName: item.kind == .station ? "play.fill" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .musicItemContextMenu(item)
        .accessibilityIdentifier("music.result.\(item.id)")
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
    }

    private func submit(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if value == term, case .failed = currentOutcome { retrySearch() }
        submittedQuery = searchQuery(for: .init(term: value, scope: scope))
        query = value
        resultDebounce.submit()
        remember(value)
        focused = false
    }

    private func selectScope(_ value: MusicSearchScope) {
        guard scope != value else { return }
        submittedQuery = searchQuery(for: .init(term: term, scope: value))
        scope = value
    }

    private func retrySearch() {
        guard let searchQuery else { return }
        cache.discardResult(for: searchQuery)
        submittedQuery = searchQuery
        retry &+= 1
    }

    private func remember(_ value: String) {
        guard !value.isEmpty else { return }
        let entry = MusicSearchHistoryEntry(term: value, scope: scope)
        let entries = history
        let recent = entries.filter { $0.scope == scope && $0.id != entry.id }.prefix(9)
        saveHistory([entry] + Array(recent) + entries.filter { $0.scope != scope })
    }

    private func saveHistory(_ entries: [MusicSearchHistoryEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        historyStore = String(decoding: data, as: UTF8.self)
    }

    private func loadResults(_ target: Request) async {
        guard !Task.isCancelled, canLoad, request == target, response?.request != target else { return }
        let query = target.query
        if let cached = cache.result(for: query) {
            response = (target, .results(cached))
            return
        }
        do {
            // 入力中は短く待ち、確定済みの検索はそのまま始める。
            if submittedQuery != query, response?.request.query != query, !cache.isLoading(query) {
                try await resultDebounce.wait(for: resultDelay)
            }
            guard !Task.isCancelled, canLoad, request == target else { return }
            let found = try await cache.loadResult(for: query) {
                let response = try await Self.search(query)
                try Task.checkCancellation()
                return MusicWorkspaceSearchResults(response, normalize: MusicSearchHistoryEntry.normalized)
            }
            guard !Task.isCancelled, canLoad, request == target else { return }
            response = (target, .results(found))
        } catch {
            guard !AppleMusicError.isCancellation(error), !Task.isCancelled, canLoad, request == target else { return }
            response = (target, .failed(PlayerSheet.message(for: error)))
        }
    }

    private var resultDelay: Duration {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled, let delay = MusicWorkspaceDemo.searchDebounce { return delay }
        #endif
        return .milliseconds(250)
    }

    private static func search(_ target: Query) async throws -> MusicSearchResults {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled {
            return try await MusicWorkspaceDemo.search(target.input.term, scope: target.input.scope)
        }
        #endif
        return switch target.input.scope {
        case .catalog: try await AppleMusicCatalog.shared.search(target.input.term)
        case .library: try await AppleMusicCatalog.shared.searchLibrary(target.input.term)
        }
    }

    private func loadSuggestions(_ target: Query) async {
        guard !Task.isCancelled, canLoad, searchQuery == target, suggestions?.query != target else { return }
        if let cached = cache.terms(for: target) {
            suggestions = (target, cached)
            return
        }
        do {
            if !cache.isLoadingTerms(target) { try await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled, canLoad, searchQuery == target else { return }
            let terms = try await cache.loadTerms(for: target) {
                let term = target.input.term
                let fetched = try await Self.fetchSuggestions(term)
                try Task.checkCancellation()
                var seen: Set<String> = [MusicSearchHistoryEntry.normalized(term)]
                return fetched.filter { seen.insert(MusicSearchHistoryEntry.normalized($0.searchTerm)).inserted }
            }
            guard !Task.isCancelled, canLoad, searchQuery == target else { return }
            suggestions = (target, terms)
        } catch { /* 候補を取得できなくても、検索結果はそのまま表示する。 */ }
    }

    private static func fetchSuggestions(_ term: String) async throws -> [MusicSearchSuggestions.Term] {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { return try await MusicWorkspaceDemo.searchSuggestions(term) }
        #endif
        return try await AppleMusicCatalog.shared.searchSuggestions(term).terms
    }

    private func loadGenres() async {
        guard !Task.isCancelled, canLoad, term.isEmpty, scope == .catalog, genres == nil else { return }
        genresFailed = false
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled {
            genres = [MusicGenreTile(id: "14", name: "ポップ"), MusicGenreTile(id: "20", name: "オルタナティブ"),
                      MusicGenreTile(id: "21", name: "ロック"), MusicGenreTile(id: "18", name: "ヒップホップ")]
            return
        }
        #endif
        do {
            let loaded = try await AppleMusicCatalog.shared.genreTiles()
            guard !Task.isCancelled, canLoad, term.isEmpty, scope == .catalog else { return }
            genres = loaded
        } catch {
            guard !Task.isCancelled, canLoad, term.isEmpty, scope == .catalog else { return }
            genresFailed = true
        }
    }
}

private struct MusicSearchHistoryEntry: Codable, Identifiable {
    let term: String
    let scope: MusicSearchScope

    var id: String { scope.rawValue + ":" + Self.normalized(term) }

    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
    }

    static func read(_ storage: String) -> [Self] {
        let saved = try? JSONDecoder().decode([Self].self, from: Data(storage.utf8))
        let entries = saved ?? storage.split(whereSeparator: \.isNewline).map { Self(term: String($0), scope: .catalog) }
        var seen = Set<String>()
        return entries.filter { !normalized($0.term).isEmpty && seen.insert($0.id).inserted }
    }
}

private struct SearchDelayedProgress: View {
    let running: Bool
    @State private var visible = false

    var body: some View {
        Group {
            if visible && running {
                ProgressView().accessibilityLabel("読み込み中")
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: running) {
            guard running else {
                visible = false
                return
            }
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            guard !Task.isCancelled else { return }
            visible = true
        }
    }
}
