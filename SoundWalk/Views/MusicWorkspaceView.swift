import MusicKit
import SoundWalkCore
import SwiftUI

/// 再生・検索・ライブラリを一つの場所で扱う。ナビゲーションは親のStackが持つ。
struct MusicWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isAppPageActive) private var active
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appNavigation) private var navigation
    @Environment(\.reducesMotion) private var reduceMotion
    @State private var isSearching = false
    @State private var searchCache = MusicWorkspaceSearchCache()
    @State private var canFocusSearch = false
    @State private var isWorkspaceVisible: Bool?
    @Remembered("workspaceBrowse") private var browse = WorkspaceBrowse.personal
    @Environment(\.showsNowPlayingBar) private var showsLegacyMiniPlayer
    @State private var sourceFailure: (mode: WorkspaceBrowse, message: String)?
    @Remembered("workspaceGenre") private var genre: MusicGenreTile? = nil
    @State private var retry = 0
    @State private var handledBrowseRetry = 0
    @State private var access = MusicAuthorization.currentStatus
    @State private var requestingAccess = false
    @State private var playingID: String?
    @Remembered("workspaceRoute") private var next: MusicDestination? = nil
    @Remembered("workspaceShelf") private var shelf: MusicHomeSection? = nil
    private var canBrowse: Bool {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { return true }
        #endif
        return access == .authorized
    }
    private var showsWorkspaceSkeleton: Bool {
        guard canBrowse else { return false }
        switch MusicPageCache.shared.home {
        case .waiting, .loading: return true
        case .ready, .failed: return false
        }
    }
    private var isDiscoveryVisible: Bool {
        active && scenePhase == .active && isWorkspaceVisible != false && !isSearching
    }

    private var browseRequest: BrowseRequest? {
        guard isDiscoveryVisible, canBrowse else { return nil }
        let revision = (browse == .personal || browse == .library) ? MusicLibrarySync.shared.revision : 0
        return BrowseRequest(mode: browse, retry: retry, revision: revision)
    }

    private struct BrowseRequest: Equatable {
        let mode: WorkspaceBrowse
        let retry: Int
        let revision: UInt64
    }
    private var browseFade: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.24) }
    private var localHistory: [MusicRecentShelf.Item] {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { return MusicWorkspaceDemo.localHistory.map(MusicRecentShelf.Item.init) }
        #endif
        return MusicRecentHistory.shared.localAlbums
    }

    private enum BrowseContent {
        enum Phase: Hashable { case loading, ready, failed }

        case loading
        case ready([MusicHomeSection])
        case failed(String)

        var phase: Phase {
            switch self {
            case .loading: .loading
            case .ready: .ready
            case .failed: .failed
            }
        }
    }

    private struct BrowsePageID: Hashable {
        let mode: WorkspaceBrowse
        let phase: BrowseContent.Phase
    }

    var body: some View {
        let browseRequest = browseRequest
        ZStack(alignment: .top) {
            discoveryScroll
                .opacity(isSearching ? 0 : 1)
                .allowsHitTesting(!isSearching)
                .accessibilityHidden(isSearching)

            if isSearching && canBrowse {
                MusicWorkspaceSearch(initialScope: browse == .library ? .library : .catalog, cache: searchCache,
                                     playingID: playingID, isPresented: $isSearching, isVisible: next == nil && genre == nil,
                                     canFocusOnEntry: canFocusSearch,
                                     onClose: { showSearch(false) },
                                     onOpen: open, onGenre: { genre = $0 })
                    .transition(.opacity.combined(with: .offset(y: -12)))
                    .zIndex(1)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(isSearching ? "検索" : "音楽")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if canBrowse && !isSearching && !showsWorkspaceSkeleton {
                    Button { showSearch(true) } label: {
                        Label("検索", systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("music.search.open")
                }
            }
        }
        .tint(AppleMusicBrandColor.pink)
        .safeAreaInset(edge: .bottom) {
            // iOS 17–25のページ式レイアウトでも、音楽ページから展開できる入口を残す。
            if showsLegacyMiniPlayer {
                MusicMiniPlayer(onTap: { [navigation] frame in
                    PlayerOrigin.frame = frame
                    navigation?.openPlayer()
                })
                .frame(height: 52).padding(.horizontal, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, 16).padding(.bottom, 8)
                .accessibilityIdentifier("music.legacyMiniPlayer")
            }
        }
        .musicDestination($next, onOpenPlayer: { [navigation] in navigation?.openPlayer() })
        .scopedDestination(item: $shelf, "workspaceShelf", identity: { $0.id }) {
            MusicShelfPage(section: $0, onOpenPlayer: { [navigation] in navigation?.openPlayer() })
        }
        .scopedDestination(item: $genre, "workspaceGenre") {
            MusicGenrePage(genre: $0, onOpenPlayer: { [navigation] in navigation?.openPlayer() })
        }
        .onNavigationVisibilityChange { isWorkspaceVisible = $0 }
        .task(id: browseRequest) {
            if let browseRequest { await load(browseRequest) }
        }
        .onAppear { access = MusicAuthorization.currentStatus }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in access = MusicAuthorization.currentStatus }
        .onChange(of: model.account) { access = MusicAuthorization.currentStatus }
        .onChange(of: canBrowse) {
            if !canBrowse {
                searchCache.clear()
                showSearch(false)
            }
        }
    }

    private func showSearch(_ visible: Bool) {
        guard isSearching != visible else { return }
        if !visible { searchCache.cancelPendingSearches() }
        canFocusSearch = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            isSearching = visible
        } completion: {
            // 検索画面の移動を終えてからキーボードにフォーカスを渡す。
            if visible && isSearching { canFocusSearch = true }
        }
    }

    private var discoveryScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("workspace.top").accessibilityHidden(true)
                    Group {
                        if showsWorkspaceSkeleton { MusicWorkspaceSkeleton() }
                        else { discovery }
                    }
                    .padding(.top, 8)
                }
                .padding(.bottom, 32)
                .frame(maxWidth: 840)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("music.workspace")
            .refreshable {
                guard !showsWorkspaceSkeleton, browse != .personal else { return }
                if browse == .library { MusicLibrarySync.shared.refresh() }
                if let request = browseRequest { await load(request, force: true) }
            }
            .onChange(of: browse) {
                var reset = Transaction(animation: nil)
                reset.disablesAnimations = true
                withTransaction(reset) { proxy.scrollTo("workspace.top", anchor: .top) }
            }
            .onChange(of: navigation?.musicFocusRequest) {
                next = nil
                shelf = nil
                genre = nil
                showSearch(false)
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { proxy.scrollTo("workspace.top", anchor: .top) }
            }
        }
    }

    private var discovery: some View {
        VStack(alignment: .leading, spacing: WorkspaceLayout.shelfSpacing) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(WorkspaceBrowse.allCases) { mode in
                        WorkspaceChip(title: mode.title, selected: browse == mode) { browse = mode }
                            .animation(browseFade, value: browse == mode)
                            .accessibilityIdentifier("music.browse.\(mode.rawValue)")
                    }
                }.padding(.horizontal, WorkspaceLayout.horizontalInset)
            }.scrollIndicators(.hidden)
            if canBrowse { browsePage }
            else { accessCard }
        }
    }

    private var browseContent: BrowseContent {
        if browse == .personal {
            switch MusicPageCache.shared.home {
            case .ready(let sections):
                return .ready(MusicLibrarySync.shared.updatingPlaylists(in: sections, inLibrary: false))
            case .failed(let error): return .failed(PlayerSheet.message(for: error))
            case .waiting, .loading: return .loading
            }
        }
        if let source = browse.source, let cached = MusicPageCache.shared.sections(source) {
            return .ready(browse == .library ? MusicLibrarySync.shared.updatingPlaylists(in: cached, inLibrary: true) : cached)
        }
        if browse == .library, let playlists = MusicLibrarySync.shared.playlistItems, !playlists.isEmpty {
            return .ready(MusicLibrarySync.shared.updatingPlaylists(in: [], inLibrary: true))
        }
        if let sourceFailure, sourceFailure.mode == browse { return .failed(sourceFailure.message) }
        return .loading
    }

    private var browsePage: some View {
        let content = browseContent
        let id = BrowsePageID(mode: browse, phase: content.phase)
        return ZStack(alignment: .topLeading) {
            // 下の棚の横スクロールとジャケットは、表示範囲に近づいてから作る。
            LazyVStack(alignment: .leading, spacing: WorkspaceLayout.shelfSpacing) {
                switch content {
                case .loading:
                    Color.clear.frame(height: 160)
                case .ready(let sections):
                    shelves(sections, mode: id.mode)
                case .failed(let message):
                    if id.mode == .personal, !localHistory.isEmpty {
                        shelves(MusicRecentShelf([]).merging(localHistory), mode: id.mode)
                    }
                    WorkspaceNotice(title: "音楽を読み込めませんでした", message: message, actionTitle: "再読み込み") {
                        if id.mode == .personal {
                            MusicPageCache.shared.prepareHome(retryIfUnavailable: true)
                        } else {
                            retry &+= 1
                        }
                    }
                    .padding(.horizontal, WorkspaceLayout.horizontalInset)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(id)
            .transition(.opacity)
        }
        .animation(browseFade, value: id)
        .overlay {
            if isDiscoveryVisible && id.phase == .loading {
                // フェードの外に置き、カテゴリの変更や読み込み完了と同時に待機を取り消す。
                DelayedBrowseProgress()
                    .id(id)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func shelves(_ sections: [MusicHomeSection], mode: WorkspaceBrowse) -> some View {
        let needsRetry = mode == .library && MusicPageCache.shared.libraryNeedsRetry
        if sections.isEmpty && !needsRetry {
            WorkspaceNotice(title: mode == .library ? "ライブラリは空です" : "表示できる音楽がありません")
                .padding(.horizontal, WorkspaceLayout.horizontalInset)
        } else {
            ForEach(sections) { section in
                if section.id == MusicHomeSection.cityChartsID {
                    CityChartRankingView(section: section, isActive: isDiscoveryVisible) { ranked in
                        WorkspaceShelf(section: ranked, playingID: playingID, onOpen: open, onSeeAll: { shelf = ranked })
                    }
                } else {
                    WorkspaceShelf(section: section, playingID: playingID, onOpen: open, onSeeAll: { shelf = section })
                }
            }
        }
        if needsRetry {
            Button("再読み込み", systemImage: "arrow.clockwise") { retry &+= 1 }
                .accessibilityIdentifier("music.library.retry")
                .padding(.horizontal, WorkspaceLayout.horizontalInset)
        }
    }

    private var accessCard: some View {
        WorkspaceNotice(title: "Apple Musicへのアクセス", message: model.authError, actionTitle: requestingAccess ? "確認中…" : access == .notDetermined ? "アクセスを許可" : "設定を開く") {
            if access == .notDetermined {
                requestingAccess = true
                Task { await model.requestMusicAccess(); access = MusicAuthorization.currentStatus; requestingAccess = false }
            } else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
        .disabled(requestingAccess).padding(.horizontal, WorkspaceLayout.horizontalInset)
    }

    private func load(_ request: BrowseRequest, force: Bool = false) async {
        guard !Task.isCancelled, browseRequest == request else { return }
        let mode = request.mode
        guard let source = mode.source else {
            MusicPageCache.shared.prepareHome()
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled { return }
            #endif
            _ = try? await MusicLibrarySync.shared.playlists()
            return
        }
        if sourceFailure?.mode == mode { sourceFailure = nil }
        let forced = force || handledBrowseRetry != request.retry
        handledBrowseRetry = request.retry
        if !forced, MusicPageCache.shared.isFresh(source) { return }
        do {
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled && !(source == .library && MusicWorkspaceDemo.usesLibraryShelfRequests) {
                _ = try await MusicPageCache.shared.load(source) { onPreview in
                    try await MusicWorkspaceDemo.loadBrowse(mode, onPreview: onPreview)
                }
                return
            }
            #endif
            _ = try await MusicPageCache.shared.load(source)
        } catch {
            guard !AppleMusicError.isCancellation(error), !Task.isCancelled, browseRequest == request,
                  MusicPageCache.shared.sections(source) == nil else { return }
            sourceFailure = (mode, PlayerSheet.message(for: error))
        }
    }

    private func open(_ item: MusicShelfItem, from sourceID: String) {
        if let route = MusicItemAction.route(for: item) {
            next = MusicDestination(route: route, artworkSourceID: sourceID, albumPreview: item.openingAlbumPreview)
            return
        }
        guard playingID == nil else { return }
        playingID = item.id
        Task {
            defer { playingID = nil }
            do {
                try await MusicItemAction.play(item, model: model)
            } catch { TopBanner.shared.report(error) }
        }
    }
}

enum WorkspaceBrowse: String, CaseIterable, Identifiable {
    case personal, library, newMusic, radio
    var id: String { rawValue }
    var title: String { switch self { case .personal: "あなたに"; case .library: "ライブラリ"; case .newMusic: "新着"; case .radio: "ラジオ" } }
    var source: MusicBrowseSource? {
        switch self {
        case .personal: nil
        case .library: .library
        case .newMusic: .newMusic
        case .radio: .radio
        }
    }
}

private struct DelayedBrowseProgress: View {
    @State private var visible = false

    var body: some View {
        Color.clear
            .overlay {
                if visible {
                    ProgressView("音楽を準備中…")
                        .accessibilityIdentifier("music.browse.progress")
                }
            }
            .task {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                visible = true
            }
    }
}

private enum WorkspaceLayout {
    static let horizontalInset: CGFloat = 20
    static let shelfSpacing: CGFloat = 24
    static let headingHeight: CGFloat = 44
    static let headingSpacing: CGFloat = 8
    static let itemSpacing: CGFloat = 14
    static let artworkSize: CGFloat = 148
    static let artworkRadius: CGFloat = 18
}

/// 選曲が終わるまで、カテゴリと棚の位置をプレースホルダで示す。
private struct MusicWorkspaceSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceLayout.shelfSpacing) {
            HStack(spacing: 8) {
                ForEach(0..<4) { _ in Self.placeholder(height: 44, radius: 22) }
            }
            ForEach(0..<3) { _ in
                VStack(alignment: .leading, spacing: WorkspaceLayout.headingSpacing) {
                    Self.placeholder(width: 156, height: 20)
                        .frame(minHeight: WorkspaceLayout.headingHeight)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: WorkspaceLayout.itemSpacing) {
                            ForEach(0..<2) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    Self.placeholder(width: WorkspaceLayout.artworkSize, height: WorkspaceLayout.artworkSize,
                                                     radius: WorkspaceLayout.artworkRadius)
                                    Self.placeholder(width: 108, height: 13)
                                    Self.placeholder(width: 74, height: 11)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, WorkspaceLayout.horizontalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("音楽を準備中")
        .accessibilityIdentifier("music.workspace.skeleton")
    }

    private static func placeholder(width: CGFloat? = nil, height: CGFloat, radius: CGFloat = 6) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.secondary.opacity(0.16))
            .frame(width: width, height: height)
    }
}

struct WorkspaceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(selected ? Color.primary : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct WorkspaceNotice: View {
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if let message {
                Text(message).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle { Button(actionTitle, action: action).font(.subheadline.weight(.semibold)).buttonStyle(.bordered).controlSize(.large) }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct WorkspaceShelf: View {
    let section: MusicHomeSection
    let playingID: String?
    let onOpen: (MusicShelfItem, String) -> Void
    let onSeeAll: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceLayout.headingSpacing) {
            Button(action: onSeeAll) {
                HStack(spacing: 6) {
                    Text(section.title)
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1, reservesSpace: true)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: WorkspaceLayout.headingHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, WorkspaceLayout.horizontalInset)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("一覧を開く")
            .accessibilityIdentifier("music.shelf.open.\(section.id)")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: WorkspaceLayout.itemSpacing) {
                    ForEach(section.items) { item in
                        MusicZoomButton(key: "workspace-\(section.id)-\(item.id)") { onOpen(item, $0) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                MusicArtwork(artwork: item.artwork, size: WorkspaceLayout.artworkSize,
                                             circle: item.kind == .artist, artworkURL: thumbnailURL(for: item),
                                             cornerRadius: WorkspaceLayout.artworkRadius, releasesWhenHidden: true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(item.subtitle ?? item.kindLabel).font(.caption).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }.frame(width: WorkspaceLayout.artworkSize, alignment: .leading)
                                .overlay { if playingID == item.id { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
                        }
                        .buttonStyle(.plain).musicItemContextMenu(item)
                        .accessibilityIdentifier("music.shelf.\(item.id)")
                    }
                }.padding(.horizontal, WorkspaceLayout.horizontalInset)
            }.scrollIndicators(.hidden)
        }
    }

    private func thumbnailURL(for item: MusicShelfItem) -> URL? {
        if let url = item.wideArtworkURL { return url }
        // カタログの画像は表示サイズで端末に残す。ライブラリ固有の画像は ArtworkImage で描く。
        guard let url = item.artwork?.url(width: 540, height: 540), url.scheme == "https" else { return nil }
        return url
    }
}
