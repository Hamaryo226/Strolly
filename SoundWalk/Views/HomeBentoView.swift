import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

@Observable
@MainActor
final class HomeNavigation {
    let playCount = SettingsPlayCount()
    @ObservationIgnored var listeningStatsCache = ListeningStatsCache()
    private(set) var isShowingSettings = false
    private(set) var isHomeVisible = true

    var canRefreshHome: Bool { isHomeVisible && !isShowingSettings }

    func updateHomeVisibility(_ visible: Bool) {
        if isHomeVisible != visible { isHomeVisible = visible }
    }

    func updateSettingsVisibility(for path: [HomeRoute]) {
        let showsSettings = path.first == .settings
        if isShowingSettings != showsSettings { isShowingSettings = showsSettings }
    }
}

struct HomeNavigationStack: View {
    let navigation: HomeNavigation
    @Remembered("homePath") private var path: [HomeRoute] = []

    var body: some View {
        let pathBinding = Binding(get: { path }, set: { next, transaction in
            withTransaction(transaction) {
                path = next
                navigation.updateSettingsVisibility(for: next)
            }
        })
        NavigationStack(path: pathBinding) {
            HomeBentoView(homeNavigation: navigation)
                .appBottomBarSafeArea()
                .navigationDestination(for: HomeRoute.self) { $0.destination(playCount: navigation.playCount) }
        }
        .navigationScope("home")
        .onAppear { navigation.updateSettingsVisibility(for: path) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            navigation.listeningStatsCache = ListeningStatsCache()
        }
    }
}

/// ホームが隠れ始めたら読み込みを止め、戻るアニメーションの後で再開する。
private struct HomeVisibleTask<Request: Equatable>: ViewModifier {
    let navigation: HomeNavigation
    let request: @MainActor () -> Request?
    let action: @MainActor (Request) async -> Void
    @Environment(\.isAppPageActive) private var isTabActive

    func body(content: Content) -> some View {
        let pending = isTabActive && navigation.canRefreshHome ? request() : nil
        content.task(id: pending, priority: .utility) {
            if let pending, !Task.isCancelled { await action(pending) }
        }
    }
}

/// ホーム。アプリの今の様子を、大きさの違うタイルを組み合わせた並び（弁当グリッド）で手短に見せる:
/// - 再生中の曲（タップでプレイヤー）
/// - 今日の足跡の小さな地図（タップで地図のページ）・今日記録した曲数・移動した距離
/// - 最近記録した曲（タップで記録の一覧）
/// - 今週いちばん聴いたアーティスト（写真を背景に。タップでリスニング分析のページ）・
///   Apple Music（最近聴いた曲のジャケットを並べた背景。タップで Apple Music のページ）
struct HomeBentoView: View {
    let homeNavigation: HomeNavigation
    @Environment(AppModel.self) private var model
    @Environment(\.appNavigation) private var navigation
    /// リスニング分析のページを開いているか
    @Remembered("stats") private var showsStats = false
    /// タップしたタイルの枠（画面全体の座標）。移る先のページをここから広げる。
    /// スクロールのたびに変わるので、画面の描き直しを起こさない入れ物に覚えておく（`@State` の値に入れると、
    /// 送っている間ずっとホーム全体を描き直し、地図の線や記録の集計も毎回作り直して重くなる）
    @State private var tileFrames = TileFrames()
    @Environment(\.modelContext) private var modelContext
    @State private var loadedHistory: HomeListeningHistory?
    @State private var loadedHistoryKey: HistoryKey?
    /// 読んだときの、記録を消した回数（`RecordChanges.deletions`）
    @State private var loadedDeletions = 0
    /// iPhone Duo を開いたとき（内側の大きな画面）・iPad の幅。タイルを大きくし、横に広がりすぎないようにする
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var dailyHeight: CGFloat = 220
    private var isWide: Bool { horizontalSizeClass == .regular }
    @State private var isLandscape = false

    private static let spacing: CGFloat = 12
    private static let corner: CGFloat = 22

    private var coordinator: RecordingCoordinator { model.coordinator }
    private var history: HomeListeningHistory? {
        loadedDeletions == RecordChanges.shared.deletions ? loadedHistory : nil
    }

    var body: some View {
        ScrollView {
            Group {
                if isWide && isLandscape {
                    // 広い横長の画面（iPhone Duo を開いて横にしたとき）: 2列に並べて、1画面に収める
                    VStack(spacing: 24) {
                        header
                        HStack(alignment: .top, spacing: 24) {
                            VStack(spacing: Self.spacing) {
                                nowPlayingTile
                                dailySection
                            }
                            musicSection
                        }
                    }
                    .frame(maxWidth: 1200)
                } else {
                    VStack(spacing: 24) {
                        header
                        nowPlayingTile
                        dailySection
                        musicSection
                    }
                    // 広い縦長の画面（iPhone Duo を開いたとき）では、横に伸びすぎないようにする
                    .frame(maxWidth: isWide ? 960 : .infinity)
                }
            }
            .padding(.horizontal, isWide ? 24 : 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { isLandscape = $0 }
        .accessibilityIdentifier("home.content")
        .background(Color(uiColor: .systemGroupedBackground))
        // 見出しと設定のボタンは中身の先頭に置き、ページと一緒に送る（上のバーは出さない）。
        // 画面名は、移った先の戻るボタンの名前のために残す
        .navigationTitle("ホーム")
        // 上のバーは隠していても、大きな見出しのままだと、下に引いたときに見えない見出しの分（約53pt）だけ
        // 戻りが途中で止まり、あとから跳ねて戻る。小さな見出しにして、引いた分だけまっすぐ戻す
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .onNavigationVisibilityChange { homeNavigation.updateHomeVisibility($0) }
        .modifier(HomeVisibleTask(navigation: homeNavigation, request: {
            HistoryKey(version: RecordChanges.shared.summaryVersion, day: Calendar.current.startOfDay(for: Date()))
        }) { historyKey in
            guard loadedHistoryKey != historyKey else { return }
            await loadPlays(for: historyKey)
        })
        .scopedDestination(isPresented: $showsStats, "stats") {
            ListeningStatsView(homeNavigation: homeNavigation, onOpenPlayer: { [navigation] in navigation?.openPlayer() })
        }
    }

    /// ページの先頭: 見出しと、設定と再生履歴のボタン（地図の画面から移した）。ページと一緒に送られる
    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Date(), format: .dateTime.month().day().weekday(.wide))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                PageHeading("ホーム")
            }
            Button { PhotoShareView.presentComposer() } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .glassCircle()
            }
            .accessibilityLabel("写真と音楽を共有")
            .accessibilityIdentifier("home.share.compose")
            NavigationLink(value: HomeRoute.settings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .glassCircle()
            }
            .accessibilityLabel("設定と再生履歴")
            .accessibilityIdentifier("home.settings")
        }
        .padding(.top, 8)
    }

    private struct HistoryKey: Equatable {
        let version: Int
        let day: Date
    }

    private func loadPlays(for key: HistoryKey) async {
        let container = modelContext.container
        let changes = RecordChanges.shared
        let deletions = changes.deletions
        let previous = history
        let changedIDs = loadedHistoryKey.flatMap { previousKey -> Set<UUID>? in
            guard previous != nil, previousKey.day == key.day else { return nil }
            return changes.summaryPlayIDsChanged(after: previousKey.version)
        }
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let context = ModelContext(container)
            let now = Date()
            if let previous, let changedIDs,
               let updated = try? previous.updating(changedIDs, in: context, today: key.day, now: now) {
                return updated
            }
            try Task.checkCancellation()
            return try HomeListeningHistory.load(in: context, today: key.day, now: now)
        }
        let history = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
        guard let history, !Task.isCancelled, key.version == RecordChanges.shared.summaryVersion,
              deletions == RecordChanges.shared.deletions else { return }
        loadedHistory = history
        loadedHistoryKey = key
        loadedDeletions = deletions
    }

    // MARK: - タイル

    private var dailySection: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Text("今日の記録")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            mapRow.frame(height: isWide ? max(300, dailyHeight) : dailyHeight)
        }
    }

    private var musicSection: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Text("あなたの音楽")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            recentTile
            pickRow.frame(height: isWide ? 260 : 216)
        }
        .frame(maxWidth: .infinity)
    }

    /// 今日の地図と、今日の数字（曲数・移動した距離）
    private var mapRow: some View {
        HStack(spacing: Self.spacing) {
            mapTile
            VStack(spacing: Self.spacing) {
                statTile(value: "\(history?.todayCount ?? 0)", unit: "曲", label: "今日記録した曲",
                         symbol: "music.note.list", tint: .pink)
                statTile(value: distanceText.value, unit: distanceText.unit, label: "聴きながらの移動",
                         symbol: "figure.walk", tint: .pink)
            }
            // 広い画面では地図を広く取り、数字のタイルは決まった幅に
            .frame(width: isWide ? 240 : nil)
        }
    }

    /// 今週よく聴いたアーティストと Apple Music
    private var pickRow: some View {
        HStack(spacing: Self.spacing) {
            HomeArtistTile(artist: history?.topArtist, navigation: homeNavigation, corner: Self.corner) {
                showsStats = true
            }
            appleMusicTile
        }
    }

    private var nowPlayingTile: some View {
        HomeNowPlayingTile(homeNavigation: homeNavigation, isHomeVisible: !showsStats)
    }

    /// 今日の足跡の小さな地図（触っても動かない。タップで地図のページへ）
    private var mapTile: some View {
        Button { open(.map, from: "map") } label: {
            ZStack(alignment: .topLeading) {
                HomeMapThumbnail(coordinator: coordinator, navigation: homeNavigation, isHomeVisible: !showsStats)
                // 地図の部品がタップを先に取ってしまうので、上に透明な面を重ねてボタンで受ける
                Color.white.opacity(0.001)
                Label("今日の地図", systemImage: "map.fill")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel("今日の地図")
        .accessibilityHint("地図のページへ")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames.frames["map"] = $0 }
    }

    private func statTile(value: String, unit: String, label: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(tint)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                Text(unit)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: Self.corner))
        .accessibilityElement(children: .combine)
    }

    /// 最近記録した曲（ジャケットを横に並べる）
    private var recentTile: some View {
        NavigationLink { RecordsView() } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近記録した曲")
                        .font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                let runs = history?.recent ?? []
                if runs.isEmpty {
                    Text("最初から最後まで聴いた曲が、歩いた道と一緒にここに並びます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                } else {
                    // 入るだけ並べる（同じアルバムが続いた所は点の分だけ幅が要るので、並べる数を減らしながら合わせる）
                    ViewThatFits(in: .horizontal) {
                        ForEach((1...max(runs.count, 1)).reversed(), id: \.self) { count in
                            recentRow(Array(runs.prefix(count)))
                        }
                    }
                }
            }
            .padding(14)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityIdentifier("home.recent")
        .accessibilityHint("記録の一覧へ")
    }

    /// 最近記録した曲の1列。同じアルバムの曲が続いた所は、ジャケットを1つにまとめ、次のジャケットとの間に
    /// まとめた曲の数だけ点を並べる（3つまで）
    private func recentRow(_ runs: [HomeListeningHistory.AlbumRun]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(runs) { run in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Artwork(url: run.first.artworkURL, size: 58, cornerRadius: 8, releasesWhenHidden: true)
                        Text(run.first.observedAt, format: .dateTime.hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if run.count > 1 {
                        HStack(spacing: 4) {
                            ForEach(0..<min(run.count - 1, 3), id: \.self) { _ in
                                Circle().frame(width: 5, height: 5)
                            }
                        }
                        .foregroundStyle(.tertiary)
                        // ジャケットの高さの真ん中に
                        .frame(height: 58)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(run.count > 1
                    ? "\(run.first.title)ほか\(run.count - 1)曲、\(run.first.album ?? run.first.artist)"
                    : "\(run.first.title)、\(run.first.artist)")
            }
            Spacer(minLength: 0)
        }
    }

    /// Apple Music のページへ。ミュージックアプリの「New Music」のカードと同じく、ぼけたピンクの面に、
    /// 真ん中に白い Apple Music のロゴ、下に最近聴いたアーティストを並べる
    private var appleMusicTile: some View {
        let names = history?.artistNames
        // 下のタブで「ミュージック」を選んだときと同じく、広げずにそのまま切り替える
        return Button { navigation?.show(.music) } label: {
            VStack(alignment: .leading, spacing: 2) {
                    Spacer(minLength: 0)
                    // 新しい Apple Music のロゴ（りんごと「music」。`AppleMusicWordmark`）を真ん中に大きく
                    AppleMusicWordmark(size: 30)
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 6)
                    Text(names == nil ? "おすすめ・検索" : "最近聴いた")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    if let names {
                        Text(names)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background { AppleMusicCardBackground() }
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel("Apple Music")
        .accessibilityHint("Apple Musicのページへ")
    }

    // MARK: - 移る

    /// タイルから広げてページを移る（枠が分からなければ、横に送って移る）
    private func open(_ page: AppPage, from tile: String) {
        if let frame = tileFrames.frames[tile] {
            navigation?.zoom(to: page, from: frame)
        } else {
            navigation?.show(page)
        }
    }

    // MARK: - 集計

    private var distanceText: (value: String, unit: String) {
        let meters = history?.todayDistance ?? 0
        if meters >= 1000 { return (String(format: "%.1f", meters / 1000), "km") }
        return ("\(Int(meters.rounded()))", "m")
    }
}

/// 写真が届いても、ホーム全体ではなくこのカードだけを更新する。
private struct HomeArtistTile: View {
    let artist: HomeListeningHistory.Artist?
    let navigation: HomeNavigation
    let corner: CGFloat
    let onOpen: () -> Void

    @State private var resolvedPhoto: (name: String, url: URL?)?
    // nil の写真も取得結果として保持し、通信エラーは次回の表示で再試行できるようにする。
    private static var photos = MusicDetailCache<String, URL?>(countLimit: 64)

    var body: some View {
        Button(action: onOpen) {
            ZStack(alignment: .bottomLeading) {
                if artist != nil {
                    PhotoCardBackground(url: backgroundURL, fallback: [.orange, .pink])
                } else {
                    Color(uiColor: .secondarySystemGroupedBackground)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if artist == nil {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.title)
                            .foregroundStyle(.pink)
                            .padding(.bottom, 12)
                    }
                    Text(artist == nil ? "リスニング分析" : "今週よく聴いたアーティスト")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(artist == nil ? Color.secondary : .white.opacity(0.8))
                    Text(artist?.name ?? "好みを見つけよう")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(artist == nil ? Color.primary : .white)
                        .lineLimit(2)
                    if let artist {
                        Text("\(artist.count)曲")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardShape(corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityIdentifier("home.listeningStats")
        .accessibilityElement(children: .combine)
        .accessibilityHint("リスニング分析のページへ")
        .modifier(HomeVisibleTask(navigation: navigation, request: { artist?.name }) { _ in
            if let artist { await loadPhoto(for: artist) }
        })
    }

    private var backgroundURL: URL? {
        guard let artist else { return nil }
        if let resolvedPhoto, resolvedPhoto.name == artist.name { return resolvedPhoto.url ?? artist.artworkURL }
        guard let cachedPhoto = Self.photos.peek(artist.name) else { return nil }
        return cachedPhoto ?? artist.artworkURL
    }

    private func loadPhoto(for artist: HomeListeningHistory.Artist) async {
        let name = artist.name
        if let cached = Self.photos.value(for: name) {
            resolvedPhoto = (name, cached)
            return
        }
        guard MusicLinks.isCatalogID(artist.trackID) else {
            resolvedPhoto = (name, nil)
            return
        }

        do {
            let photo = try await AppleMusicCatalog.shared.artistPhoto(ofTrack: artist.trackID, matching: name)
            guard !Task.isCancelled else { return }
            Self.photos.insert(photo, for: name)
            resolvedPhoto = (name, photo)
        } catch {
            if !Task.isCancelled { resolvedPhoto = (name, nil) }
        }
    }
}

/// 再生の更新はこのタイルだけで受け取り、設定の裏では遷移前の表示を保つ。
private struct HomeNowPlayingTile: View {
    let homeNavigation: HomeNavigation
    let isHomeVisible: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.appNavigation) private var navigation
    @Environment(\.isAppPageActive) private var isTabActive
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastPlayback: NowPlaying?
    @State private var freshTrack: TrackInfo?

    private var isVisible: Bool {
        isTabActive && scenePhase == .active && isHomeVisible && homeNavigation.canRefreshHome
    }

    var body: some View {
        let active = isVisible
        let now = active ? model.coordinator.nowPlaying : lastPlayback
        // 記録側の再生情報がまだ追いついていなければ、復帰時に読み取った曲を先に出す。
        let track = now.flatMap { playback in
            freshTrack.flatMap { $0.id == playback.track.id ? nil : $0 } ?? playback.track
        }
        Button {
            if now != nil { navigation?.openPlayer() } else { navigation?.show(.music) }
        } label: {
            HStack(spacing: 14) {
                Artwork(url: track?.artworkURL, size: 96, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let now {
                            NowPlayingIndicator(isPlaying: now.isPlaying, color: .pink, height: 11, isVisible: active)
                        }
                        Text(now == nil ? "音楽を聴く" : (now?.isPlaying == true ? "再生中" : "一時停止中"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.pink)
                    }
                    Text(track?.title ?? "今日の一曲を見つけよう")
                        .font(.title3.bold())
                        .lineLimit(2)
                    Text(track?.artist ?? "Apple Musicを開く")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(minHeight: 128)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityIdentifier("home.nowPlaying")
        .accessibilityHint(now == nil ? "Apple Musicのページへ" : "プレイヤーを開く")
        .onChange(of: now, initial: true) { previous, current in
            guard active else { return }
            if lastPlayback != current { lastPlayback = current }
            if previous?.track.id != current?.track.id { freshTrack = nil }
        }
        .onChange(of: active, initial: true) { _, visible in
            guard visible else { return }
            let fresh = model.currentTrackPreview()
            freshTrack = fresh?.id == model.coordinator.nowPlaying?.track.id ? nil : fresh
        }
    }
}

/// タイルの枠を覚えておく入れ物（観測されないので、書き換えても画面は描き直さない）
private final class TileFrames {
    var frames: [String: CGRect] = [:]
}

/// 位置が更新されたときは、この地図だけが足跡を読み直す。
private struct HomeMapThumbnail: View {
    let coordinator: RecordingCoordinator
    let navigation: HomeNavigation
    let isHomeVisible: Bool
    @Environment(\.isAppPageActive) private var isPageActive
    @Environment(\.isExpandedPlayerPresented) private var isExpandedPlayerPresented
    @State private var isInViewport = false
    @State private var lastTrail: [RecordingTrailStroke] = []

    private var showsTrail: Bool {
        guard isPageActive, navigation.canRefreshHome else { return false }
        if #available(iOS 18.0, *) { return isInViewport }
        return true
    }

    var body: some View {
        let needsUpdates = showsTrail && isHomeVisible && !isExpandedPlayerPresented
        let liveTrail = needsUpdates ? coordinator.displayTrail : nil
        Group {
            if #available(iOS 18.0, *) {
                HomeTrailMap(trail: liveTrail ?? lastTrail).equatable()
                    .onScrollVisibilityChange(threshold: 0.01) { isInViewport = $0 }
            } else {
                HomeTrailMap(trail: liveTrail ?? lastTrail).equatable()
            }
        }
        .onChange(of: liveTrail, initial: true) { _, trail in
            if let trail, lastTrail != trail { lastTrail = trail }
        }
        .task(id: needsUpdates) {
            if needsUpdates { await coordinator.observeTrailWhileVisible() }
        }
    }
}

private struct HomeTrailMap: View, Equatable {
    let trail: [RecordingTrailStroke]

    var body: some View {
        Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: []) {
            UserAnnotation()
            ForEach(trail) { line in
                line.geometry.content
                    .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
    }
}

private extension View {
    /// タイルの下地。Liquid Glass の角の丸い面（iOS 26 より前は、グループの背景の上に浮かぶ面）
    @ViewBuilder
    func tile() -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
                .contentShape(shape)
        } else {
            background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
                .contentShape(shape)
        }
    }
}

/// 写真のカードの背景（ミュージックアプリの「あなたへのピックアップ」のアルバムのカード）。写真をカードいっぱいに敷き、
/// 下の方は写真をだんだん強くぼかしながら、写真の色（暗くしたもの）へ溶かす（文字が読めるように）。
/// 写真がなければ fallback の色のグラデーション
private struct PhotoCardBackground: View {
    let url: URL?
    let fallback: [Color]
    @State private var tint: Color?

    var body: some View {
        ZStack {
            LinearGradient(colors: fallback, startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url {
                // 写真の大きさでカードが広がらないよう、カードの大きさの面に重ねて切り抜く
                GeometryReader { proxy in
                    // アーティストの写真はほぼ正方形。縦長のカードに敷きつめると左右が切れて人が見切れるので、
                    // 縦長のときは写真を幅いっぱい・上寄せで全部見せ、その下はぼかした写真でつなぐ（ミュージックアプリのカードと同じ）
                    let tall = proxy.size.height > proxy.size.width * 1.05
                    SizedArtworkImage(url: url) { phase in
                        if let image = phase.image {
                            ZStack(alignment: .top) {
                                image.resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .blur(radius: tall ? 24 : 0, opaque: true)
                                    .clipped()
                                if tall {
                                    image.resizable().scaledToFit()
                                        .frame(width: proxy.size.width)
                                        // 写真の下の端は、ぼかした写真へ溶かす
                                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.75),
                                                                     .init(color: .clear, location: 1)],
                                                             startPoint: .top, endPoint: .bottom))
                                }
                            }
                            // 下の方だけ、ぼかした写真を重ねる（だんだん強くぼける）
                            .overlay {
                                if !tall {
                                    image.resizable().scaledToFill()
                                        .frame(width: proxy.size.width, height: proxy.size.height)
                                        .blur(radius: 16, opaque: true)
                                        .clipped()
                                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                                                     .init(color: .black, location: 0.8)],
                                                             startPoint: .top, endPoint: .bottom))
                                }
                            }
                            .transition(.opacity)
                        } else { Color.clear }
                    }
                }
                .clipped()
            }
            LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                   .init(color: (tint ?? .black).opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.easeOut(duration: 0.3), value: url)
        .task(id: url) {
            let color: Color? = if let url { await AlbumTint.color(for: url) } else { nil }
            guard !Task.isCancelled else { return }
            tint = color
        }
    }
}

/// Apple Music のカードの背景（ミュージックアプリの「New Music」のカードのような、ぼけた赤とピンクの面）
private struct AppleMusicCardBackground: View {
    private static let red = Color(red: 0.93, green: 0.2, blue: 0.24)
    private static let pink = Color(red: 0.96, green: 0.55, blue: 0.62)
    private static let light = Color(red: 0.99, green: 0.78, blue: 0.8)

    var body: some View {
        if #available(iOS 18.0, *) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.62, 0.42], [1, 0.5],
                [0, 1], [0.45, 1], [1, 1]
            ], colors: [
                Self.pink, Self.red, Self.light,
                Self.red, Self.light, Self.red,
                Self.pink, Self.red, Self.pink
            ])
        } else {
            LinearGradient(colors: [Self.red, Self.pink, Self.red], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private extension View {
    /// 写真・地図のカードの形。中身を少し内側で角丸に切り抜き、その周りを Liquid Glass の縁で包む
    /// （中身がカードいっぱいだとガラスが隠れるので、縁の分だけ内側に入れる）。
    /// iOS 26 より前は、角を丸めて細い縁を付けるだけ
    @ViewBuilder
    func cardShape(_ corner: CGFloat) -> some View {
        let outer = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(iOS 26.0, *) {
            let inset: CGFloat = 5
            clipShape(RoundedRectangle(cornerRadius: corner - inset, style: .continuous))
                .padding(inset)
                .glassEffect(.regular.interactive(), in: outer)
                .contentShape(outer)
        } else {
            clipShape(outer)
                .overlay { outer.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                .contentShape(outer)
        }
    }
}

/// 押している間だけ少し縮める。iOS 26 以降はタイルの Liquid Glass（interactive）が押した動きを出すので、
/// こちらでは縮めない（同じ面に2つの変形のアニメーションが重なると、ガラスの光り方が崩れる）
private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            configuration.label
                .foregroundStyle(.primary)
        } else {
            configuration.label
                .foregroundStyle(.primary)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.snappy(duration: 0.2), value: configuration.isPressed)
        }
    }
}
