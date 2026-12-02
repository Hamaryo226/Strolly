import MapKit
import SoundWalkCore
import SwiftUI

/// 共有する振り返り（週・月・年）。歩いた道（1色の線だけ）と、その期間によく聴いたアーティスト・ジャンル・曲
struct RecapShareData {
    struct Artist {
        let name: String
        /// アーティストの写真（読めなければ、いちばん聴いたその人の曲のジャケット）
        var artworkURL: URL?
        let trackID: String?
    }

    struct Song {
        let title: String
        let artist: String
        var artworkURL: URL?
        let trackID: String?
    }

    let title: String
    let distance: String
    let walkDays: Int
    let songCount: Int
    /// 歩いた道（全部の曲の線）
    let lines: [[GeoPoint]]
    var artists: [Artist]
    /// 多く聴いたジャンル（カタログの曲から数える。読めるまでは空）
    var genres: [String] = []
    /// いちばん聴いた曲から2曲
    var songs: [Song]
    /// 曲ごとの聴いた回数（ジャンルを数える元）
    let trackPlays: [(id: String, count: Int)]
    let shareTitle: String

    var hasRoute: Bool { lines.contains { $0.count >= 2 } }

    init(recap: WeeklyRecap, lines: [[GeoPoint]]) {
        title = recap.title
        distance = TimeText.distance(recap.distanceMeters)
        walkDays = recap.walkDays
        songCount = recap.uniqueSongCount
        self.lines = lines
        artists = recap.topArtists.map { Artist(name: $0.name, artworkURL: $0.artworkURL, trackID: $0.trackID) }
        songs = recap.topSongs.prefix(2).map { Song(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL, trackID: $0.trackID) }
        trackPlays = recap.trackPlays
        shareTitle = "\(recap.title)の振り返り — \(distance)・\(recap.uniqueSongCount)曲"
    }

    /// 読むジャケット・写真の URL
    var artworkURLs: [URL] {
        var seen = Set<URL>()
        return (songs.compactMap(\.artworkURL) + artists.compactMap(\.artworkURL)).filter { seen.insert($0).inserted }
    }

    /// カタログの曲から、ジャンル・アーティストの写真・ないジャケットを読んで入れる
    mutating func fillFromCatalog() async {
        let ids = Set(trackPlays.prefix(25).map(\.id) + artists.compactMap(\.trackID) + songs.compactMap(\.trackID))
            .filter { MusicLinks.isCatalogID($0) }
        var found: [String: (genres: [String], artist: URL?, artwork: URL?)] = [:]
        await withTaskGroup(of: (String, [String], URL?, URL?)?.self) { group in
            for id in ids {
                group.addTask {
                    guard let song = try? await AppleMusicCatalog.shared.song(id: id) else { return nil }
                    return (id, song.genreNames, song.artists?.first?.artwork?.url(width: 300, height: 300),
                            song.artwork?.url(width: 600, height: 600))
                }
            }
            for await case let (id, genres, artist, artwork)? in group { found[id] = (genres, artist, artwork) }
        }
        // ジャンルは聴いた回数で重みをつける（「ミュージック」は全部の曲につくので数えない）
        var weight: [String: Int] = [:]
        for play in trackPlays {
            for genre in found[play.id]?.genres ?? [] where genre != "ミュージック" && genre != "Music" {
                weight[genre, default: 0] += play.count
            }
        }
        if !weight.isEmpty {
            genres = weight.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(3).map(\.key)
        }
        for i in artists.indices {
            if let id = artists[i].trackID, let url = found[id]?.artist ?? (ShareArtworkLoader.isUsable(artists[i].artworkURL) ? nil : found[id]?.artwork) {
                artists[i].artworkURL = url
            }
        }
        for i in songs.indices where !ShareArtworkLoader.isUsable(songs[i].artworkURL) {
            if let id = songs[i].trackID, let url = found[id]?.artwork { songs[i].artworkURL = url }
        }
    }
}

/// 振り返りの地図。決まった大きさ（形ごとの縦横比）の中に、歩いた道が収まるぎりぎりまで寄せて撮り、1色の線だけを描く
enum RecapShareMap {
    /// 線の色
    static let color = WalkShareData.routeColor

    static func render(lines: [[GeoPoint]], size: CGSize, dark: Bool) async -> UIImage? {
        guard let rect = RouteMapBounds.covering(lines.lazy.filter { $0.count >= 2 }, pointSize: 0) else { return nil }
        // 線の太さと光の分だけ縁を空け、地図の縦横比に合わせて広げる（近すぎる道は、200m 四方までは寄らない）
        let margin: CGFloat = 16
        let minSpan = 200 * MKMapPointsPerMeterAtLatitude(rect.origin.coordinate.latitude)
        let perPoint = max(max(rect.width, minSpan) / (size.width - margin * 2),
                           max(rect.height, minSpan) / (size.height - margin * 2))
        let width = size.width * perPoint, height = size.height * perPoint
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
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
            cg.setStrokeColor(UIColor(color).cgColor)
            cg.setLineWidth(3.5)
            // 同じ色の淡い光を下に（線は1色のまま）
            cg.setShadow(offset: .zero, blur: 6, color: UIColor(color).withAlphaComponent(dark ? 0.9 : 0.5).cgColor)
            for line in lines where line.count >= 2 {
                guard !Task.isCancelled else { return }
                for (i, p) in line.enumerated() {
                    let point = shot.point(for: p.clCoordinate)
                    i == 0 ? cg.move(to: point) : cg.addLine(to: point)
                }
                cg.strokePath()
            }
        }
        return Task.isCancelled ? nil : image
    }
}

/// 振り返りの共有の画像。上に期間と数字、決まった枠の地図、その下によく聴いたアーティスト・ジャンル・曲
struct RecapShareCard: View {
    let data: RecapShareData
    let map: UIImage?
    let artworks: [URL: UIImage]
    let tint: Color
    let style: ShareCardStyle
    let format: ShareCardFormat

    /// 地図の枠（形ごとに大きさと縦横比を決めておく。地図はこの大きさで撮る）
    static func mapSize(_ format: ShareCardFormat) -> CGSize {
        switch format {
        case .story: return CGSize(width: 320, height: 200)   // 16:10
        case .square: return CGSize(width: 328, height: 128)  // 約 2.56:1
        }
    }

    var body: some View {
        let size = format.size
        ZStack {
            ShareCardBackground(style: style, tint: tint, artwork: data.songs.first?.artworkURL.flatMap { artworks[$0] })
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
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(style.foreground)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.top, 12)
            numbers.padding(.top, 12)
            mapView(Self.mapSize(.story), radius: 22).padding(.top, 16)
            if !data.artists.isEmpty {
                label("よく聴いたアーティスト").padding(.top, 18)
                artistRow.padding(.top, 8)
            }
            if !data.genres.isEmpty {
                genreRow.padding(.top, 14)
            }
            if !data.songs.isEmpty {
                label("よく聴いた曲").padding(.top, 16)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(data.songs.enumerated()), id: \.offset) { _, song in songRow(song, side: 44) }
                }.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
    }

    /// 歩いた距離・日数・曲の種類（大きな数字と小さな説明）
    private var numbers: some View {
        HStack(alignment: .firstTextBaseline, spacing: 22) {
            number(data.distance, "移動した")
            number("\(data.walkDays)日", "歩いた日")
            number("\(data.songCount)曲", "聴いた曲")
        }
    }

    private func number(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 19, weight: .bold).monospacedDigit()).foregroundStyle(style.foreground)
            Text(caption).font(.system(size: 11, weight: .semibold)).foregroundStyle(style.secondary)
        }
        .lineLimit(1)
    }

    /// よく聴いたアーティスト（丸い写真と名前。いちばん聴いた人を少し大きく）
    private var artistRow: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Array(data.artists.enumerated()), id: \.offset) { index, artist in
                let side: CGFloat = index == 0 ? 72 : 60
                VStack(spacing: 6) {
                    image(artist.artworkURL, side: side, symbol: "music.mic")
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(style.foreground.opacity(0.12), lineWidth: 0.5) }
                        .frame(height: 72, alignment: .bottom)
                    Text(artist.name)
                        .font(.system(size: 12, weight: index == 0 ? .bold : .semibold))
                        .foregroundStyle(index == 0 ? style.foreground : style.secondary)
                        .lineLimit(1)
                }
                .frame(width: 92)
            }
        }
    }

    private var genreRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(data.genres.enumerated()), id: \.offset) { index, genre in
                Text(genre)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(style.foreground.opacity(index == 0 ? 1 : 0.8))
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(style.plate, in: Capsule())
                    .overlay { Capsule().strokeBorder(style.foreground.opacity(index == 0 ? 0.3 : 0), lineWidth: 1) }
            }
        }
    }

    private func songRow(_ song: RecapShareData.Song, side: CGFloat) -> some View {
        HStack(spacing: 10) {
            image(song.artworkURL, side: side, symbol: "music.note")
                .clipShape(RoundedRectangle(cornerRadius: side * 0.16, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.system(size: side > 36 ? 14 : 12, weight: .semibold)).foregroundStyle(style.foreground)
                Text(song.artist).font(.system(size: side > 36 ? 12 : 11)).foregroundStyle(style.secondary)
            }
            .lineLimit(1)
        }
    }

    // MARK: 正方形

    /// 上に期間と数字、横長の地図、下に左右で アーティスト と 曲
    private var square: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(data.title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                FootnoteLogo(style: .glyph, size: 16).foregroundStyle(style.foreground)
            }
            Text("\(data.distance)・\(data.walkDays)日・\(data.songCount)曲")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(style.secondary)
                .lineLimit(1)
                .padding(.top, 2)
            mapView(Self.mapSize(.square), radius: 16).padding(.top, 10)
            if !data.genres.isEmpty { genreRow.padding(.top, 10) }
            HStack(alignment: .top, spacing: 12) {
                if !data.artists.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        label("アーティスト")
                        ForEach(Array(data.artists.enumerated()), id: \.offset) { _, artist in
                            HStack(spacing: 7) {
                                image(artist.artworkURL, side: 22, symbol: "music.mic").clipShape(Circle())
                                Text(artist.name).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(style.foreground).lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !data.songs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        label("曲")
                        ForEach(Array(data.songs.enumerated()), id: \.offset) { _, song in songRow(song, side: 32) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    // MARK: 部品

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(style.secondary)
    }

    /// 決まった枠の地図（道がない期間は、ジャケットの色の板に歩く記号）
    private func mapView(_ size: CGSize, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            if let map {
                Image(uiImage: map).resizable()
            } else {
                LinearGradient(colors: [tint, ShareTint.darker(tint, by: 0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "figure.walk").font(.system(size: 44, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(style.foreground.opacity(0.1), lineWidth: 0.5) }
    }

    @ViewBuilder
    private func image(_ url: URL?, side: CGFloat, symbol: String) -> some View {
        if let url, let image = artworks[url] {
            Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side).clipped()
        } else {
            ShareArtworkPlaceholder(tint: tint, symbol: symbol, side: side)
        }
    }
}

/// 振り返りの共有の前に、画像を確かめる画面（形と色を選んで送る。散歩の共有と同じ作り）
struct RecapShareView: View {
    @State var data: RecapShareData
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var format = ShareCardFormat.story
    @State private var style = ShareCardStyle.dark
    @State private var artworks: [URL: UIImage] = [:]
    @State private var tint: Color = .gray
    /// 撮った地図（形と、昼・夜の色ごと）
    @State private var maps: [ShareCardRenderSelection.Map: UIImage] = [:]
    @State private var failedMap: ShareCardRenderSelection.Map?
    @State private var rendered: ShareCardRenderSelection.Image?
    @State private var loaded = false

    @MainActor
    static func present(_ data: RecapShareData) {
        ShareSheetPresenter.present { close in RecapShareView(data: data, onClose: close) }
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
                    ShareCardImagePreview(format: format, selection: readySelection, source: .recap,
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
                ShareCardExportButton(selection: readySelection, rendered: rendered, source: .recap,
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
        style = colorScheme == .dark ? .dark : .light
        var filled = data
        await filled.fillFromCatalog()
        guard !Task.isCancelled else { return }
        data = filled
        await withTaskGroup(of: (URL, UIImage?).self) { group in
            for url in data.artworkURLs {
                // 背景のぼかしに使う、いちばん聴いた曲のジャケットは大きめに
                let pixels = url == data.songs.first?.artworkURL ? 800 : 360
                group.addTask { (url, await ArtworkCache.shared.image(url, pixels: pixels)) }
            }
            for await (url, image) in group {
                if let image { artworks[url] = image }
            }
        }
        guard !Task.isCancelled else { return }
        tint = ShareTint.color(of: data.songs.first?.artworkURL.flatMap { artworks[$0] }, fallbackKey: data.title)
        loaded = true
    }

    private func prepareMap(_ request: ShareCardRenderSelection.Map) async {
        guard !Task.isCancelled, request == mapRequest, maps[request] == nil else { return }
        if failedMap == request { failedMap = nil }
        let map = await RecapShareMap.render(lines: data.lines, size: RecapShareCard.mapSize(request.format), dark: request.isDark)
        guard !Task.isCancelled, request == mapRequest else { return }
        if let map {
            maps[request] = map
        } else {
            failedMap = request
        }
    }

    private func makeCard(_ selection: ShareCardRenderSelection) -> RecapShareCard {
        RecapShareCard(data: data, map: maps[selection.map], artworks: artworks, tint: tint,
                      style: selection.style, format: selection.format)
    }
}
