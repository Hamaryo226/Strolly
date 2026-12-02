import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 振り返り（週・月・年）。その間に歩いた地図・曲数・距離・歩いた日数・よく聴いた曲とアーティスト・いちばん歩いた日を1枚にまとめ、
/// 画像にして共有できる（Apple Music Replay の、場所つきの版）。左右の矢印で前の週・月・年も見られる
struct WeeklyRecapView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.displayScale) private var displayScale
    @State private var selection = Selection(period: .week, start: RecapPeriod.week.start(of: Date()))
    @State private var loaded: LoadedRecap?
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var routes: LoadedRoutes?
    @State private var snapshot: LoadedMap?
    @State private var mapBackground = RouteSnapshot.BackgroundCache<MKMapSnapshotter.Snapshot> { viewport in
        await RouteSnapshot.background(for: viewport)
    }
    @State private var artwork: LoadedArtwork?
    /// 画面の幅（カードの幅を合わせる）
    @State private var cardSpace: CGFloat = 392

    private var artworkPixels: Int { ArtworkCache.bucket(forPoints: max(1, min(cardSpace - 32, 560) - 40), scale: displayScale) }

    private struct Selection: Equatable {
        let period: RecapPeriod
        var start: Date
    }

    private struct Request: Equatable {
        let selection: Selection
        let version: Int
        let summaryVersion: Int
        let deletions: Int
        let retry: Int

        var target: LoadTarget { LoadTarget(selection: selection, deletions: deletions, retry: retry) }
    }

    private struct LoadTarget: Equatable {
        let selection: Selection
        let deletions: Int
        let retry: Int
    }

    private struct LoadedRecap {
        var request: Request
        let recap: WeeklyRecap
        let routeSource: WeeklyRecap.RouteSource
        var routesID = UUID()
    }

    private enum ReadResult: Sendable {
        case unchanged, routes, recap(WeeklyRecap, WeeklyRecap.RouteSource)
    }

    private struct LoadedRoutes {
        let id: UUID
        let target: LoadTarget
        var version: Int
        let geometry: WeeklyRecap.RouteSource.Geometry?
        let bounds: MKMapRect?
    }

    private struct ArtworkRequest: Equatable {
        let url: URL
        let pixels: Int
        let retry: Int
    }

    private struct LoadedArtwork {
        let request: ArtworkRequest
        let image: UIImage?
    }

    private struct MapRequest: Equatable {
        let geometryID: UUID
        let viewport: RouteSnapshot.Viewport
    }

    private struct LoadedMap {
        let request: MapRequest
        let image: UIImage?
    }

    private var request: Request {
        let records = RecordChanges.shared
        return Request(selection: selection, version: records.version, summaryVersion: records.summaryVersion,
                       deletions: records.deletions, retry: retry)
    }

    private var displayed: LoadedRecap? {
        guard let loaded, loaded.request.selection == selection,
              loaded.request.deletions == RecordChanges.shared.deletions else { return nil }
        return loaded
    }

    private var displayedRoutes: LoadedRoutes? {
        guard let displayed, let routes, routes.target == displayed.request.target else { return nil }
        return routes
    }

    private var shareLines: [[GeoPoint]]? {
        guard let displayed, let routes = displayedRoutes, routes.id == displayed.routesID else { return nil }
        return routes.geometry?.lines
    }

    private var artworkRequest: ArtworkRequest? {
        guard let displayed, let url = displayed.recap.topSongs.first?.artworkURL else { return nil }
        return ArtworkRequest(url: url, pixels: artworkPixels, retry: displayed.request.retry)
    }

    private var displayedArtwork: LoadedArtwork? {
        guard let artwork, artwork.request.url == artworkRequest?.url else { return nil }
        return artwork
    }

    private var mapRequest: MapRequest? {
        guard let routes = displayedRoutes, let geometry = routes.geometry, let bounds = routes.bounds else { return nil }
        let artwork = displayedArtwork
        guard artworkRequest == nil || artwork != nil else { return nil }
        // ジャケットがあれば地図は下に横長で、なければ上に大きく（正方形）
        let size = artwork?.image != nil ? CGSize(width: 400, height: 200) : CGSize(width: 360, height: 360)
        return MapRequest(geometryID: geometry.id, viewport: .init(bounds: bounds, size: size, dark: true))
    }

    private var periodPicker: Binding<RecapPeriod> {
        Binding(get: { selection.period }, set: { period in
            guard period != selection.period else { return }
            selection = Selection(period: period, start: period.start(of: Date()))
        })
    }

    var body: some View {
        let request = request
        let displayed = displayed
        let refresh = displayed?.request.target == request.target && displayed?.request != request ? request : nil
        let recap = displayed?.recap
        let routes = displayedRoutes
        let routesFailed = routes != nil && routes?.id == displayed?.routesID && routes?.geometry == nil
        let invalidBounds = routes?.geometry?.lines.isEmpty == false && routes?.bounds == nil
        let artworkRequest = artworkRequest
        let mapRequest = mapRequest
        let map = snapshot?.request == mapRequest ? snapshot : nil
        let period = request.selection.period
        ScrollView {
            VStack(spacing: 16) {
                PageHeading("振り返り").padding(.horizontal, 16)
                Picker("期間", selection: periodPicker) {
                    ForEach(RecapPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                weekPicker
                if loadFailed || routesFailed {
                    Button("もう一度読み込む", systemImage: "arrow.clockwise") { retry += 1 }
                }
                if let recap, !recap.isEmpty {
                    RecapCard(recap: recap, snapshot: map?.image,
                              snapshotFailed: (map != nil && map?.image == nil) || routesFailed || invalidBounds,
                              hasRoutes: routes?.geometry.map { !$0.lines.isEmpty }, artwork: displayedArtwork?.image,
                              width: min(cardSpace - 32, 560))
                    // 歩いた道（1色の線）と、よく聴いたアーティスト・ジャンル・曲の画像を、形と色を選んで確かめてから送る
                    Button {
                        guard let current = self.displayed, let lines = self.shareLines else { return }
                        RecapShareView.present(RecapShareData(recap: current.recap, lines: lines))
                    } label: {
                        Label("画像で共有", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(shareLines == nil)
                    .padding(.horizontal, 16)
                } else if recap != nil {
                    ContentUnavailableView {
                        Label { Text("この\(period.label)の記録はありません") } icon: { FootnoteLogo(style: .glyph, size: 48) }
                    } description: {
                        Text("曲を聴きながら歩くと、\(period.label)ごとにまとまります")
                    }
                        .padding(.top, 40)
                }
            }
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardSpace = $0 }
        .background(Color(uiColor: .systemGroupedBackground))
        // 見出しは中身の先頭に置き、送っても上のバーに画面名を出さない（戻るボタンだけ残す）
        .appBottomBarSafeArea()
        .navigationTitle("振り返り")
        .hidesBarTitle()
        .task(id: request.target) { await loadSelection(request.target) }
        .task(id: refresh) {
            if let refresh { await load(refresh, isInitial: false) }
        }
        .task(id: displayed?.routesID) { await loadRoutes(displayed) }
        .task(id: artworkRequest) { await loadArtwork(artworkRequest) }
        .task(id: mapRequest) { await loadMap(mapRequest) }
        .onDisappear { mapBackground.reset() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            mapBackground.discardCachedBackground()
        }
    }

    private var weekPicker: some View {
        let period = selection.period
        return HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("前の\(period.label)")
            Spacer()
            Text(period.title(selection.start)).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .disabled(selection.start >= period.start(of: Date()))
                .accessibilityLabel("次の\(period.label)")
        }
        .font(.title3)
        .padding(.horizontal, 24)
    }

    private func move(_ steps: Int) {
        selection.start = Calendar.current.date(byAdding: selection.period.component, value: steps, to: selection.start) ?? selection.start
    }

    private func loadSelection(_ target: LoadTarget) async {
        let request = request
        guard request.target == target, loaded?.request.target != target else { return }
        await load(request, isInitial: true)
    }

    private func accepts(_ request: Request, isInitial: Bool) -> Bool {
        guard !Task.isCancelled else { return false }
        return isInitial ? self.request.target == request.target : self.request == request
    }

    private func load(_ request: Request, isInitial: Bool) async {
        guard accepts(request, isInitial: isInitial) else { return }
        loadFailed = false
        let previous = displayed.flatMap { $0.request.retry == request.retry ? $0 : nil }
        let records = RecordChanges.shared
        let summaryChanges = previous.flatMap { records.summaryPlayIDsChanged(after: $0.request.summaryVersion) }
        let mapChanges = previous.flatMap { records.playIDsChanged(after: $0.request.version) }
        let previousSource = previous?.routeSource
        let container = context.container
        let period = request.selection.period
        let start = request.selection.start
        let result: ReadResult? = await RecordPageReader.fetch {
            let context = ModelContext(container)
            if let previousSource {
                switch try previousSource.updateNeeded(summaryChanges: summaryChanges, mapChanges: mapChanges, in: context) {
                case .unchanged: return .unchanged
                case .routes: return .routes
                case .recap: break
                }
            }
            let (recap, routes) = try WeeklyRecap.load(period: period, start: start, context: context)
            return .recap(recap, routes)
        }
        // 初回の集計中に更新が来ても表示を開始し、その後で差分を確認する。
        guard accepts(request, isInitial: isInitial) else { return }
        switch result {
        case .unchanged:
            loaded?.request = request
            if routes?.id == loaded?.routesID { routes?.version = request.version }
        case .routes:
            loaded?.request = request
            loaded?.routesID = UUID()
        case let .recap(recap, source):
            loaded = LoadedRecap(request: request, recap: recap, routeSource: source)
        case nil:
            loadFailed = true
        }
    }

    private func loadRoutes(_ recap: LoadedRecap?) async {
        guard !Task.isCancelled, displayed?.routesID == recap?.routesID else { return }
        guard let recap, !recap.recap.isEmpty else {
            routes = nil
            return
        }
        guard routes?.id != recap.routesID else { return }
        let target = recap.request.target
        let previous = routes.flatMap { $0.target == target ? $0 : nil }
        if previous == nil { routes = nil }
        let changes = previous.flatMap { RecordChanges.shared.playIDsChanged(after: $0.version) }
        let source = recap.routeSource
        let container = context.container
        let previousGeometry = previous?.geometry
        let previousBounds = previous?.bounds
        let result = await RecordPageReader.fetch {
            let geometry = try source.geometry(updating: previousGeometry, changes: changes, in: ModelContext(container))
            let bounds = geometry.id == previousGeometry?.id ? previousBounds : RouteMapBounds.covering(geometry.lines)
            try Task.checkCancellation()
            return (geometry: geometry, bounds: bounds)
        }
        guard !Task.isCancelled, let displayed, displayed.routesID == recap.routesID else { return }
        routes = LoadedRoutes(id: recap.routesID, target: target, version: displayed.request.version,
                             geometry: result?.geometry, bounds: result?.bounds)
    }

    private func loadArtwork(_ request: ArtworkRequest?) async {
        guard !Task.isCancelled, artworkRequest == request else { return }
        guard let request else {
            artwork = nil
            return
        }
        guard artwork?.request != request else { return }
        let image = await ArtworkCache.shared.image(request.url, pixels: request.pixels)
        guard !Task.isCancelled, artworkRequest == request else { return }
        artwork = LoadedArtwork(request: request, image: image)
    }

    private func loadMap(_ request: MapRequest?) async {
        guard !Task.isCancelled, mapRequest == request else { return }
        guard let request, let lines = displayedRoutes?.geometry?.lines else {
            snapshot = nil
            if displayedRoutes?.bounds == nil { mapBackground.reset() }
            return
        }
        guard snapshot?.request != request else { return }
        let background = await mapBackground.background(for: request.viewport)
        guard !Task.isCancelled, mapRequest == request else { return }
        let color = UIColor(red: 1, green: 0.4, blue: 0.5, alpha: 1)
        let map: UIImage?
        if let background {
            map = await RouteSnapshot.draw(paths: lines, color: color, size: request.viewport.size, on: background)
        } else {
            map = nil
        }
        guard !Task.isCancelled, mapRequest == request else { return }
        snapshot = LoadedMap(request: request, image: map)
    }
}

/// 振り返りのカード（画面に出すもの。共有の画像は `WalkShareCard`）。ホームのタイルと同じく、いくつかのカードに分けて並べる:
/// いちばん上は、期間といちばん聴いた曲のジャケットを大きく出したカード（アプリ名は入れない）（背景はそのジャケットを大きくぼかして暗くしたもの。
/// プレイヤーの没入表示と同じで、フェードは使わない）。その下に数字・歩いた道・よく聴いた曲・ハイライト。
/// ジャケットのない曲（デモの曲など）は、いちばん上に地図を出す
private struct RecapCard: View {
    let recap: WeeklyRecap
    let snapshot: UIImage?
    let snapshotFailed: Bool
    let hasRoutes: Bool?
    let artwork: UIImage?
    /// カードの幅
    var width: CGFloat = 360

    private static let spacing: CGFloat = 12

    var body: some View {
        VStack(spacing: Self.spacing) {
            hero
            stats
            if artwork != nil { routeCard }
            if recap.topSongs.count > 1 { topSongsCard }
            highlights
        }
        .frame(width: width)
    }

    // MARK: - いちばん上

    /// いちばん聴いた曲（ジャケットがなければ、歩いた道の地図）
    private var hero: some View {
        let top = recap.topSongs.first
        return VStack(alignment: .leading, spacing: 16) {
            Text(recap.title).font(.headline)
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
                    .frame(width: width - 40, height: width - 40)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            } else {
                map(height: width - 40)
            }
            if let top {
                VStack(alignment: .leading, spacing: 4) {
                    Text(artwork == nil ? "よく聴いた曲" : "いちばん聴いた曲")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                    Text(top.title).font(.title2.bold()).lineLimit(2)
                    Text("\(top.artist)・\(top.count)回").font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: width, alignment: .leading)
        .background { backdrop }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// 背景: ジャケットを大きくぼかして色を強め、一様に暗くしたもの（カード全体を覆う）
    private var backdrop: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height)
            ZStack {
                Color(white: 0.12)
                if let artwork {
                    Image(uiImage: artwork).resizable().scaledToFill()
                        .frame(width: 120, height: 120)
                        .clipped()
                        .blur(radius: 12, opaque: true)
                        .saturation(1.5)
                        .scaleEffect(side * 1.3 / 120)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    Color.black.opacity(0.4)
                }
            }
        }
        .clipped()
    }

    // MARK: - 数字

    private var stats: some View {
        HStack(spacing: Self.spacing) {
            stat(value: "\(recap.songCount)", unit: "曲", label: "記録した曲", icon: "music.note", tint: .pink)
            stat(value: TimeText.distance(recap.distanceMeters), unit: nil, label: "移動した距離", icon: "figure.walk", tint: .blue)
            stat(value: "\(recap.walkDays)", unit: "日", label: "歩いた日", icon: "calendar", tint: .orange)
        }
    }

    private func stat(value: String, unit: String?, label: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title2.bold().monospacedDigit())
                if let unit { Text(unit).font(.footnote.bold()).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 歩いた道

    private var routeCard: some View {
        ZStack(alignment: .topLeading) {
            map(height: 200, rounded: false)
            Label("歩いた道", systemImage: "map")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.5), in: Capsule())
                .foregroundStyle(.white)
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func map(height: CGFloat, rounded: Bool = true) -> some View {
        // 地図の画像は枠に合わせて切り取る（画像の大きさで枠が広がらないよう、重ねて描く）
        Color.white.opacity(0.08)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .overlay {
                if let snapshot {
                    Image(uiImage: snapshot).resizable().scaledToFill()
                        .accessibilityLabel("歩いた道の地図")
                } else if hasRoutes == false || snapshotFailed {
                    Label(hasRoutes == false ? "ルートがありません" : "地図を表示できません", systemImage: "map")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: rounded ? 14 : 0, style: .continuous))
    }

    // MARK: - よく聴いた曲

    private var topSongsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("よく聴いた曲").font(.headline)
            ForEach(Array(recap.topSongs.enumerated()), id: \.offset) { index, song in
                HStack(spacing: 12) {
                    Text("\(index + 1)").font(.title3.bold().monospacedDigit())
                        .foregroundStyle(index == 0 ? AnyShapeStyle(.pink) : AnyShapeStyle(.secondary))
                        .frame(width: 22)
                    Artwork(url: song.artworkURL, size: 44, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("\(song.count)回").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22)
    }

    // MARK: - ハイライト

    @ViewBuilder
    private var highlights: some View {
        let artist = recap.topArtist
        let best = recap.bestDay
        if artist != nil || best != nil {
            HStack(alignment: .top, spacing: Self.spacing) {
                if let artist {
                    highlight(icon: "music.microphone", tint: .purple, label: "いちばん聴いたアーティスト",
                              value: artist, detail: nil)
                }
                if let best {
                    highlight(icon: "figure.walk", tint: .green, label: "いちばん歩いた日",
                              value: best.day.formatted(.dateTime.month().day().weekday(.abbreviated)),
                              detail: TimeText.distance(best.meters))
                }
            }
        }
    }

    private func highlight(icon: String, tint: Color, label: String, value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            Text(value).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .glassCard(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }
}
