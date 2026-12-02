import MapKit
import SoundWalkCore
import SwiftUI

/// 共有する1日の散歩（振り返りは `RecapShareData`）。地図に描く曲ごとの道と、画像に書く見出し・数字・曲の並び。
/// 道は1色（アプリのルートの青）で描く
struct WalkShareData {
    /// 地図に描く1曲の道
    struct Song: Sendable {
        let title: String
        let artist: String
        var artworkURL: URL?
        let colorIndex: Int
        /// ジャケットの URL がないときに、カタログから読み直すための曲の ID
        var trackID: String? = nil
        /// 点を減らした線（ルートのない曲は空）
        let lines: [[GeoPoint]]
    }

    /// 曲の並びの1行（右に「3回」などを添えられる）
    struct Row {
        let title: String
        let artist: String
        var artworkURL: URL?
        let colorIndex: Int
        var trailing: String? = nil
        var trackID: String? = nil
    }

    /// 数字の小さな板（記号と文字）
    struct Chip {
        let symbol: String
        let text: String
    }

    /// 大きな見出し（「10月27日」「10月20日〜10月26日」）
    let title: String
    let subtitle: String?
    let chips: [Chip]
    /// 正方形の日付の板に書く短い数字（「5曲・3.42km」）
    let compactStats: String
    var songs: [Song]
    /// 縦長の画像に並べる曲（3曲まで出し、残りは「ほか n 曲」）
    var rows: [Row]
    /// 道を1色で描くか（1日の記録）
    let singleColor: Bool
    /// 曲の数（「ほか n 曲」に使う）
    let songCount: Int
    /// 共有シートの見出し
    let shareTitle: String

    var hasRoute: Bool { songs.contains { !$0.lines.isEmpty } }

    /// 1色で描くときの道の色（アプリのアイコンのルートの青）
    static let routeColor = Color(red: 0.04, green: 0.53, blue: 0.98)

    /// 曲の道の色
    func color(_ index: Int) -> Color { singleColor ? Self.routeColor : RoutePalette.color(at: index) }

    /// 1日の記録の画面の曲（聴いた順）とルートから作る
    init(day: Date, plays: [DayRecordPlay], routes: [DayRoute], distanceMeters: Double, timeSpan: String?) {
        let byID = Dictionary(routes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let songs = plays.enumerated().map { index, play in
            let route = byID[play.playID]
            return Song(title: play.title, artist: play.artist, artworkURL: play.artworkURL,
                        colorIndex: route?.colorIndex ?? index, trackID: play.trackID, lines: route?.lines ?? [])
        }
        self.init(day: day, songs: songs, distanceMeters: distanceMeters, timeSpan: timeSpan)
    }

    /// 1日の散歩（聴いた順の曲）
    init(day: Date, songs: [Song], distanceMeters: Double, timeSpan: String?) {
        let date = day.formatted(.dateTime.month().day())
        let distance = TimeText.distance(distanceMeters)
        title = date
        subtitle = nil
        chips = [Chip(symbol: "music.note", text: "\(songs.count)曲"), Chip(symbol: "figure.walk", text: distance)]
            + (timeSpan.map { [Chip(symbol: "clock", text: $0)] } ?? [])
        compactStats = "\(songs.count)曲・\(distance)"
        self.songs = songs
        rows = songs.prefix(3).map {
            Row(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL, colorIndex: $0.colorIndex, trackID: $0.trackID)
        }
        singleColor = true
        songCount = songs.count
        shareTitle = "\(date)の散歩 — \(songs.count)曲・\(distance)"
    }

    /// 先に読むジャケットの URL（曲の並び・背景・ルートのない日の絵の分。地図の上の印の分は、地図を撮ってから読む）
    var artworkURLs: [URL] {
        var seen = Set<URL>()
        return (rows.compactMap(\.artworkURL) + songs.compactMap(\.artworkURL)).filter { seen.insert($0).inserted }.prefix(6).map { $0 }
    }

    /// ジャケットの URL がない・使えない（musicKit:// など）曲の ID（Apple Music のカタログの曲だけ。以前の Spotify の曲は読まない）
    var trackIDsMissingArtwork: [String] {
        var seen = Set<String>()
        return (rows.map { ($0.artworkURL, $0.trackID) } + songs.map { ($0.artworkURL, $0.trackID) })
            .compactMap { url, id in ShareArtworkLoader.isUsable(url) ? nil : id }
            .filter { MusicLinks.isCatalogID($0) && seen.insert($0).inserted }
    }

    /// カタログから読み直したジャケットの URL を入れる
    mutating func fill(artwork urls: [String: URL]) {
        guard !urls.isEmpty else { return }
        for i in songs.indices where !ShareArtworkLoader.isUsable(songs[i].artworkURL) {
            if let id = songs[i].trackID, let url = urls[id] { songs[i].artworkURL = url }
        }
        for i in rows.indices where !ShareArtworkLoader.isUsable(rows[i].artworkURL) {
            if let id = rows[i].trackID, let url = urls[id] { rows[i].artworkURL = url }
        }
    }
}

/// 散歩の地図の画像。MKMapSnapshotter で地図を撮り、曲ごとの色の線を白い縁取りつきで描く。
/// ジャケットの印は SwiftUI で上に重ねるので、印を置く場所（画像の中の点）も返す
enum WalkShareMap {
    struct Pin {
        let point: CGPoint
        let artworkURL: URL?
        let colorIndex: Int
    }

    struct Rendered {
        let image: UIImage
        let pins: [Pin]
    }

    /// avoid: 印を置かない所（上に重ねる日付の板など）
    static func render(_ data: WalkShareData, size: CGSize, dark: Bool, maxPins: Int, avoid: CGRect = .null) async -> Rendered? {
        guard let rect = RouteMapBounds.covering(data.songs.lazy.flatMap(\.lines)) else { return nil }
        // 印のジャケットが上にはみ出さないよう、上を広めに空ける
        let padX = rect.width * 0.2 + 300
        let padY = rect.height * 0.2 + 300
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: rect.minX - padX, y: rect.minY - padY * 1.6,
                                    width: rect.width + padX * 2, height: rect.height + padY * 2.6)
        options.size = size
        options.scale = 3
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        options.pointOfInterestFilter = .excludingAll
        guard let shot = await RouteSnapshot.capture(options) else { return nil }

        let image = UIGraphicsImageRenderer(size: size).image { context in
            shot.image.draw(at: .zero)
            let cg = context.cgContext
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            // 縁取り（全部の線の下に先に描き、線が交わっても色の線が途切れないように）
            cg.setStrokeColor(UIColor.white.withAlphaComponent(dark ? 0.75 : 0.95).cgColor)
            cg.setLineWidth(8)
            for song in data.songs {
                guard !Task.isCancelled else { return }
                stroke(song.lines, in: cg, shot: shot)
            }
            cg.setLineWidth(4.5)
            for song in data.songs {
                guard !Task.isCancelled else { return }
                cg.setStrokeColor(UIColor(data.color(song.colorIndex)).cgColor)
                stroke(song.lines, in: cg, shot: shot)
            }
            // 歩き始めと終わり（白い丸に、その曲の色の縁）
            let ends = [data.songs.first { !$0.lines.isEmpty }.flatMap { s in s.lines.first?.first.map { ($0, s.colorIndex) } },
                        data.songs.last { !$0.lines.isEmpty }.flatMap { s in s.lines.last?.last.map { ($0, s.colorIndex) } }]
            for case let (point, colorIndex)? in ends {
                let center = shot.point(for: point.clCoordinate)
                let circle = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
                cg.setFillColor(UIColor.white.cgColor)
                cg.fillEllipse(in: circle)
                cg.setStrokeColor(UIColor(data.color(colorIndex)).cgColor)
                cg.setLineWidth(3.5)
                cg.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
            }
        }
        guard !Task.isCancelled else { return nil }
        return Rendered(image: image, pins: pins(data, shot: shot, size: size, max: maxPins, avoid: avoid))
    }

    private static func stroke(_ lines: [[GeoPoint]], in cg: CGContext, shot: MKMapSnapshotter.Snapshot) {
        for line in lines where line.count >= 2 {
            for (i, p) in line.enumerated() {
                let point = shot.point(for: p.clCoordinate)
                i == 0 ? cg.move(to: point) : cg.addLine(to: point)
            }
            cg.strokePath()
        }
    }

    /// ジャケットの印を置く場所。曲のいちばん長い線の真ん中に置き、印どうしが重なるもの・端に寄りすぎるものは省く。
    /// 左下は地図の「マップ」の表記があるので空けておく
    private static func pins(_ data: WalkShareData, shot: MKMapSnapshotter.Snapshot, size: CGSize, max: Int, avoid: CGRect) -> [Pin] {
        let candidates = data.songs.enumerated().compactMap { index, song -> (Int, Pin)? in
            guard let line = song.lines.max(by: { $0.count < $1.count }), !line.isEmpty else { return nil }
            let point = shot.point(for: line[line.count / 2].clCoordinate)
            return (index, Pin(point: point, artworkURL: song.artworkURL, colorIndex: song.colorIndex))
        }
        // ジャケットのある曲・まだ出していないジャケットの曲を先に
        var seen = Set<URL>()
        let ordered = candidates.sorted { a, b in
            (a.1.artworkURL != nil ? 0 : 1, a.0) < (b.1.artworkURL != nil ? 0 : 1, b.0)
        }
        var chosen: [(Int, Pin)] = []
        for candidate in ordered where chosen.count < max {
            let p = candidate.1.point
            guard p.x > 30, p.x < size.width - 30, p.y > 64, p.y < size.height - 12 else { continue }
            guard !(p.x < 90 && p.y > size.height - 40) else { continue }
            // 印の絵（線の上に立つジャケット）が板に重ならないように
            guard !CGRect(x: p.x - 26, y: p.y - 56, width: 52, height: 56).intersects(avoid) else { continue }
            guard chosen.allSatisfy({ hypot($0.1.point.x - p.x, $0.1.point.y - p.y) > 58 }) else { continue }
            if let url = candidate.1.artworkURL, !seen.insert(url).inserted { continue }
            chosen.append(candidate)
        }
        // 聴いた順に重ねる（あとの曲が上）
        return chosen.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// 散歩の共有の画像。地図の上に曲ごとの色の線とジャケットの印を載せ、日付・曲数・距離・時間と、聴いた曲を添える。
/// 縦長は 地図 + 曲の並び、正方形は地図を全面に出して日付の板を重ねる
struct WalkShareCard: View {
    let data: WalkShareData
    let map: WalkShareMap.Rendered?
    /// 読み終えたジャケット
    let artworks: [URL: UIImage]
    let tint: Color
    let style: ShareCardStyle
    let format: ShareCardFormat

    /// 地図の大きさ（地図はこの大きさで撮る）
    static func mapSize(_ format: ShareCardFormat) -> CGSize {
        switch format {
        case .story: return CGSize(width: 328, height: 296)
        case .square: return format.size
        }
    }

    static func maxPins(_ format: ShareCardFormat) -> Int { format == .story ? 6 : 5 }

    /// 地図の上で印を置かない所（正方形の左上の日付の板）
    static func pinAvoid(_ format: ShareCardFormat) -> CGRect {
        format == .square ? CGRect(x: 0, y: 0, width: 275, height: 130) : .null
    }

    var body: some View {
        let size = format.size
        ZStack {
            ShareCardBackground(style: style, tint: tint, artwork: data.artworkURLs.first.flatMap { artworks[$0] })
            switch format {
            case .story: story
            case .square: square
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, style.isDark ? .dark : .light)
    }

    // MARK: 縦長

    private var story: some View {
        VStack(alignment: .leading, spacing: 0) {
            FootnoteLogo(style: .glyph, size: 20).foregroundStyle(style.foreground)
            Text(data.title)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(style.foreground)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.top, 14)
            if let subtitle = data.subtitle {
                Text(subtitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
            }
            stats.padding(.top, 12)
            mapView(size: Self.mapSize(.story), rounded: true)
                .padding(.top, 14)
            songList.padding(.top, 14)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private var stats: some View {
        HStack(spacing: 6) {
            ForEach(Array(data.chips.enumerated()), id: \.offset) { _, item in chip(item.symbol, item.text) }
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(style.plate, in: Capsule())
    }

    /// 聴いた曲（3曲まで。線と同じ色の印つき）
    private var songList: some View {
        let shown = data.rows.prefix(3)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, song in
                HStack(spacing: 10) {
                    if !data.singleColor {
                        Capsule().fill(data.color(song.colorIndex)).frame(width: 4, height: 30)
                    }
                    artwork(song.artworkURL, tint: data.color(song.colorIndex), side: 34, radius: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(style.foreground)
                        Text(song.artist).font(.system(size: 12)).lineLimit(1)
                            .foregroundStyle(style.secondary)
                    }
                    Spacer(minLength: 0)
                    if let trailing = song.trailing {
                        Text(trailing).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(style.secondary)
                    }
                }
            }
            if data.songCount > shown.count {
                Text("ほか\(data.songCount - shown.count)曲")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(style.secondary)
                    .padding(.leading, 14)
            }
        }
    }

    // MARK: 正方形

    /// 地図を全面に。左上に日付の板（左下は地図の「マップ」の表記があるので空ける）
    private var square: some View {
        ZStack(alignment: .topLeading) {
            mapView(size: format.size, rounded: false)
            VStack(alignment: .leading, spacing: 2) {
                FootnoteLogo(style: .glyph, size: 17).foregroundStyle(style.foreground)
                    .padding(.bottom, 4)
                Text(data.title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(data.compactStats)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(style.isDark ? Color.black.opacity(0.62) : Color.white.opacity(0.88),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(14)
        }
    }

    // MARK: 部品

    /// 地図とジャケットの印。ルートのない日は、ジャケットを並べた絵にする
    @ViewBuilder
    private func mapView(size: CGSize, rounded: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: rounded ? 22 : 0, style: .continuous)
        ZStack(alignment: .topLeading) {
            if let map {
                Image(uiImage: map.image).resizable().frame(width: size.width, height: size.height)
                ForEach(Array(map.pins.enumerated()), id: \.offset) { _, pin in
                    pinView(pin).position(x: pin.point.x, y: pin.point.y - 27)
                }
            } else {
                collage(size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(style.foreground.opacity(0.08), lineWidth: 0.5) }
    }

    /// 地図の上のジャケットの印（白い縁・下に線の色の小さな三角）
    private func pinView(_ pin: WalkShareMap.Pin) -> some View {
        let color = data.color(pin.colorIndex)
        return VStack(spacing: -1) {
            artwork(pin.artworkURL, tint: color, side: 40, radius: 9)
                .padding(3)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Triangle().fill(.white).frame(width: 12, height: 7)
        }
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }

    private func collage(size: CGSize) -> some View {
        let urls = Array(data.artworkURLs.prefix(4))
        let side = min(size.width, size.height) * 0.36
        return ZStack {
            LinearGradient(colors: [tint, ShareTint.darker(tint, by: 0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: -side * 0.3) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    artwork(url, tint: tint, side: side, radius: 12)
                        .rotationEffect(.degrees(Double(index - urls.count / 2) * 6))
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                }
            }
            if urls.isEmpty {
                Image(systemName: "figure.walk").font(.system(size: 64, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func artwork(_ url: URL?, tint: Color, side: CGFloat, radius: CGFloat) -> some View {
        Group {
            if let url, let image = artworks[url] {
                Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side)
            } else {
                ShareArtworkPlaceholder(tint: tint, side: side)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// 散歩の共有の前に、画像を確かめる画面。形と色を選んで、画像を送る（写真に保存もできる）
struct WalkShareView: View {
    /// ジャケットの URL を読み直したら入れ替える
    @State var data: WalkShareData
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var format = ShareCardFormat.story
    @State private var style = ShareCardStyle.dark
    @State private var artworks: [URL: UIImage] = [:]
    @State private var tint: Color = .gray
    /// 撮った地図（形と、昼・夜の色ごと。選び直したときに撮り直さない）
    @State private var maps: [ShareCardRenderSelection.Map: WalkShareMap.Rendered] = [:]
    @State private var failedMap: ShareCardRenderSelection.Map?
    @State private var rendered: ShareCardRenderSelection.Image?
    @State private var loaded = false

    @MainActor
    static func present(_ data: WalkShareData) {
        ShareSheetPresenter.present { close in WalkShareView(data: data, onClose: close) }
    }

    private var selection: ShareCardRenderSelection { .init(format: format, style: style) }
    private var mapRequest: ShareCardRenderSelection.Map? { loaded && data.hasRoute ? selection.map : nil }

    private var readySelection: ShareCardRenderSelection? {
        guard loaded else { return nil }
        if let mapRequest, maps[mapRequest] == nil, failedMap != mapRequest { return nil }
        return selection
    }

    var body: some View {
        let mapRequest = mapRequest
        let readySelection = readySelection
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ShareCardImagePreview(format: format, selection: readySelection, source: .walk,
                                          rendered: $rendered, card: makeCard)
                        .frame(maxHeight: 420)
                        .padding(.horizontal, format == .square ? 24 : 60)
                    ShareCardOptions(format: $format, style: $style, tint: tint)
                        .padding(.horizontal, 20)
                }
                .padding(.vertical, 16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                ShareCardExportButton(selection: readySelection, rendered: rendered, source: .walk,
                                      title: data.shareTitle, card: makeCard) { preparing in
                    Label(preparing ? "画像を準備中…" : "画像を共有", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle("共有")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる", action: onClose) }
            }
        }
        .task { await load() }
        .task(id: mapRequest) {
            if let mapRequest { await prepareMap(mapRequest) }
        }
    }

    private func load() async {
        guard !loaded else { return }
        // 最初は画面の明るさに合わせる
        style = colorScheme == .dark ? .dark : .light
        // ジャケットの URL がない曲は、カタログから読み直す（多すぎるときは、画像に出しやすい前のほうの曲だけ）
        var urls: [String: URL] = [:]
        await withTaskGroup(of: (String, URL?).self) { group in
            for id in data.trackIDsMissingArtwork.prefix(30) {
                group.addTask { (id, await ShareArtworkLoader.catalogURL(trackID: id)) }
            }
            for await (id, url) in group {
                if let url { urls[id] = url }
            }
        }
        guard !Task.isCancelled else { return }
        data.fill(artwork: urls)
        let artworkURLs = data.artworkURLs
        await loadArtworks(artworkURLs, background: artworkURLs.first)
        guard !Task.isCancelled else { return }
        tint = ShareTint.color(of: artworkURLs.first.flatMap { artworks[$0] }, fallbackKey: data.title)
        loaded = true
    }

    /// まだ読んでいないジャケットを、まとめて読む
    private func loadArtworks(_ urls: [URL], background: URL? = nil) async {
        let missing = Set(urls).subtracting(artworks.keys)
        guard !missing.isEmpty, !Task.isCancelled else { return }
        await withTaskGroup(of: (URL, UIImage?).self) { group in
            for url in missing {
                group.addTask {
                    if url == background, let large = await ArtworkCache.shared.image(url, pixels: 800) {
                        return (url, large)
                    }
                    return (url, await ArtworkCache.shared.image(url, pixels: 360))
                }
            }
            for await (url, image) in group {
                guard !Task.isCancelled else { return }
                if let image { artworks[url] = image }
            }
        }
    }

    private func prepareMap(_ request: ShareCardRenderSelection.Map) async {
        guard !Task.isCancelled, request == mapRequest, maps[request] == nil else { return }
        if failedMap == request { failedMap = nil }
        let format = request.format
        let map = await WalkShareMap.render(data, size: WalkShareCard.mapSize(format), dark: request.isDark,
                                            maxPins: WalkShareCard.maxPins(format), avoid: WalkShareCard.pinAvoid(format))
        guard !Task.isCancelled, request == mapRequest else { return }
        // 地図を撮ってから、その地図の印で使うジャケットを読む。
        await loadArtworks(map?.pins.compactMap(\.artworkURL) ?? [])
        guard !Task.isCancelled, request == mapRequest else { return }
        if let map {
            maps[request] = map
        } else {
            failedMap = request
        }
    }

    private func makeCard(_ selection: ShareCardRenderSelection) -> WalkShareCard {
        WalkShareCard(data: data, map: maps[selection.map], artworks: artworks, tint: tint,
                      style: selection.style, format: selection.format)
    }
}
