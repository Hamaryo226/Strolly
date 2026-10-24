import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// ホーム。アプリの今の様子を、大きさの違うタイルを組み合わせた並び（弁当グリッド）で手短に見せる:
/// - 再生中の曲（タップでプレイヤー）
/// - 今日の足跡の小さな地図（タップで地図のページ）・今日記録した曲数・歩いた距離
/// - 最近記録した曲（タップで記録の一覧）
/// - 今週いちばん聴いたアーティスト（写真を背景に。タップでアーティストのページ）・
///   Apple Music（最近聴いた曲のジャケットを並べた背景。タップで Apple Music のページ）
struct HomeBentoView: View {
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showAppPage) private var showAppPage
    @Environment(\.zoomToAppPage) private var zoomToAppPage
    @Environment(\.openMusicRoute) private var openMusicRoute
    /// 今週いちばん聴いたアーティスト（Apple Music のカタログで見つかれば、写真と ID）
    @State private var topArtistInfo: ArtistRef?
    @State private var topArtistImage: URL?
    /// タップしたタイルの枠（画面全体の座標）。移る先のページをここから広げる。
    /// スクロールのたびに変わるので、画面の描き直しを起こさない入れ物に覚えておく（`@State` の値に入れると、
    /// 送っている間ずっとホーム全体を描き直し、地図の線や記録の集計も毎回作り直して重くなる）
    @State private var tileFrames = TileFrames()
    @Environment(\.modelContext) private var modelContext
    /// 最近記録し終えた曲（新しい順。この1週間の曲と、新しい200曲の多い方）。
    /// `@Query` だと歩いている間の保存のたびに全部を読み直して重いので、開いたときと記録が変わったとき（`RecordChanges`）だけ読む
    @State private var loadedPlays: [TrackPlayRecord] = []
    /// 読んだときの、記録を消した回数（`RecordChanges.deletions`）
    @State private var loadedDeletions = 0

    private static let spacing: CGFloat = 12
    private static let corner: CGFloat = 22

    private var coordinator: RecordingCoordinator { model.coordinator }
    /// 読んだ記録。ほかの画面で記録を消したあとは、読み直すまで空（消えた記録に触らない）
    private var plays: [TrackPlayRecord] {
        loadedDeletions == RecordChanges.shared.deletions ? loadedPlays : []
    }
    private var today: [TrackPlayRecord] {
        let start = Calendar.current.startOfDay(for: Date())
        return plays.prefix { $0.observedAt >= start }.map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Self.spacing) {
                nowPlayingTile
                HStack(spacing: Self.spacing) {
                    mapTile
                    VStack(spacing: Self.spacing) {
                        statTile(value: "\(today.count)", unit: "曲", label: "今日記録した曲",
                                 symbol: "music.note.list", tint: .pink)
                        statTile(value: distanceText.value, unit: distanceText.unit, label: "曲を聴きながら歩いた距離",
                                 symbol: "figure.walk", tint: .blue)
                    }
                }
                .frame(height: 240)
                recentTile
                HStack(spacing: Self.spacing) {
                    topArtistTile
                    appleMusicTile
                }
                // ミュージックアプリの「あなたへのピックアップ」のカードのように縦長に
                .frame(height: 230)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("ホーム")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            // 設定と再生履歴（地図の画面から移した）
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    HistoryView()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("設定と再生履歴")
            }
        }
        .task(id: RecordChanges.shared.version) { loadPlays() }
    }

    /// この1週間の曲と、新しい200曲を読み、多い方を使う（どちらも新しい順なので、多い方がもう一方を含む）
    private func loadPlays() {
        let processed = TrackPlayStatus.processed.rawValue
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let week = (try? modelContext.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= weekAgo },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]))) ?? []
        var recentDescriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                                sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        recentDescriptor.fetchLimit = 200
        let recent = (try? modelContext.fetch(recentDescriptor)) ?? []
        loadedPlays = week.count >= recent.count ? week : recent
        loadedDeletions = RecordChanges.shared.deletions
    }

    // MARK: - タイル

    /// 再生中の曲（大きく、ジャケットの上に）
    private var nowPlayingTile: some View {
        let now = coordinator.nowPlaying
        return Button {
            if now != nil { onOpenPlayer() } else { open(.music, from: "nowPlaying") }
        } label: {
            HStack(spacing: 16) {
                Artwork(url: now?.track.artworkURL, size: 116, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let now {
                            NowPlayingIndicator(isPlaying: now.isPlaying, color: .pink, height: 11)
                        }
                        Text(now == nil ? "再生していません" : (now?.isPlaying == true ? "再生中" : "一時停止中"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.pink)
                    }
                    Text(now?.track.title ?? "曲を流して歩きましょう")
                        .font(.title3.bold())
                        .lineLimit(2)
                    Text(now?.track.artist ?? "Apple Musicで曲を探す")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(height: 144)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityHint(now == nil ? "Apple Musicのページへ" : "プレイヤーを開く")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames.frames["nowPlaying"] = $0 }
    }

    /// 今日の足跡の小さな地図（触っても動かない。タップで地図のページへ）
    private var mapTile: some View {
        Button { open(.map, from: "map") } label: {
            ZStack(alignment: .topLeading) {
                Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: []) {
                    UserAnnotation()
                    ForEach(coordinator.displayTrail.indices, id: \.self) { index in
                        MapPolyline(coordinates: coordinator.displayTrail[index])
                            .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .allowsHitTesting(false)
                // 地図の部品がタップを先に取ってしまうので、上に透明な面を重ねてボタンで受ける
                Color.white.opacity(0.001)
                Label("今日の地図", systemImage: "map.fill")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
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
        .tile()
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
                if plays.isEmpty {
                    Text("最初から最後まで聴いた曲が、歩いた道と一緒にここに並びます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                } else {
                    HStack(spacing: 10) {
                        ForEach(plays.prefix(5)) { play in
                            VStack(alignment: .leading, spacing: 4) {
                                Artwork(url: play.artworkURL, size: 58, cornerRadius: 8)
                                Text(play.observedAt, format: .dateTime.hour().minute())
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(play.title)、\(play.artist)")
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(14)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityHint("記録の一覧へ")
    }

    /// 今週いちばん聴いたアーティスト。ミュージックアプリの「あなたへのピックアップ」のアルバムのカードと同じく、
    /// 写真をカードいっぱいに敷き、下の方は写真をぼかしながら写真の色へ溶かして、その上に小さな見出し・太い名前・曲数を置く。
    /// 写真が読めなければ、そのアーティストの曲のジャケット。タップするとアーティストのページへ
    private var topArtistTile: some View {
        let top = topArtist
        return Button {
            if let artist = topArtistInfo { openMusicRoute?(.artist(artist)) }
        } label: {
            ZStack(alignment: .bottomLeading) {
                PhotoCardBackground(url: topArtistImage ?? top?.artworkURL, fallback: [.orange, .pink])
                VStack(alignment: .leading, spacing: 2) {
                    Text("今週よく聴いたアーティスト")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(top?.name ?? "まだありません")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let top {
                        Text("\(top.count)曲")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .disabled(topArtistInfo == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(topArtistInfo == nil ? "" : "アーティストのページへ")
        .task(id: top?.name) { await loadTopArtist(top) }
    }

    /// Apple Music のページへ。ミュージックアプリの「New Music」のカードと同じく、ぼけたピンクの面に、
    /// 右上に公式のアイコン、真ん中に大きな白い名前、下に最近聴いたアーティストを並べる
    private var appleMusicTile: some View {
        Button { open(.music, from: "appleMusic") } label: {
            VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Spacer()
                        AppleMusicMark(size: 24)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    Text("Apple\nMusic")
                        .font(.system(size: 28, weight: .bold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 6)
                    Text(recentArtists.isEmpty ? "おすすめ・検索" : "最近聴いた")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    if !recentArtists.isEmpty {
                        Text(recentArtistsText)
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames.frames["appleMusic"] = $0 }
        .accessibilityHint("Apple Musicのページへ")
    }

    /// 最近聴いたアーティスト（新しい順。同じアーティストは1回。4人まで）
    private var recentArtists: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for play in plays where !play.artist.isEmpty && seen.insert(play.artist).inserted {
            result.append(play.artist)
            if result.count == 4 { break }
        }
        return result
    }

    /// 「A、B、C、およびその他」（ミュージックアプリのカードと同じ書き方）
    private var recentArtistsText: String {
        let names = recentArtists
        let more = Set(plays.prefix(200).map(\.artist)).count > names.count
        return names.joined(separator: "、") + (more ? "、およびその他" : "")
    }

    /// いちばん聴いたアーティストの写真を Apple Music のカタログから読む（そのアーティストの曲から、曲のアーティストをたどる）
    private func loadTopArtist(_ top: (name: String, count: Int, trackID: String?, artworkURL: URL?)?) async {
        topArtistInfo = nil
        topArtistImage = nil
        guard let top, let trackID = top.trackID, MusicLinks.isCatalogID(trackID) else { return }
        let artists = await AppleMusicCatalog.shared.artists(ofTrack: trackID)
        guard let artist = artists.first(where: { LyricsQuery.matches($0.name, top.name) }) ?? artists.first else { return }
        topArtistInfo = artist
        topArtistImage = try? await AppleMusicCatalog.shared.artistPage(id: artist.id).imageURL
    }

    // MARK: - 移る

    /// タイルから広げてページを移る（枠が分からなければ、横に送って移る）
    private func open(_ page: AppPage, from tile: String) {
        if let frame = tileFrames.frames[tile], let zoomToAppPage {
            zoomToAppPage(page, frame)
        } else {
            showAppPage?(page)
        }
    }

    // MARK: - 集計

    private var distanceText: (value: String, unit: String) {
        let meters = today.compactMap(\.distanceMeters).reduce(0, +)
        if meters >= 1000 { return (String(format: "%.1f", meters / 1000), "km") }
        return ("\(Int(meters.rounded()))", "m")
    }

    /// 今週いちばん聴いたアーティスト（名前・曲数と、写真を探すための最近の曲・そのジャケット）
    private var topArtist: (name: String, count: Int, trackID: String?, artworkURL: URL?)? {
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let groups = Dictionary(grouping: plays.prefix { $0.observedAt >= weekAgo }, by: \.artist)
        guard let top = groups.max(by: { $0.value.count < $1.value.count }) else { return nil }
        // plays は新しい順。カタログの曲を優先する
        let sample = top.value.first { MusicLinks.isCatalogID($0.trackID) } ?? top.value.first
        return (top.key, top.value.count, sample?.trackID, top.value.lazy.compactMap(\.artworkURL).first)
    }
}

/// タイルの枠を覚えておく入れ物（観測されないので、書き換えても画面は描き直さない）
private final class TileFrames {
    var frames: [String: CGRect] = [:]
}

private extension View {
    /// タイルの下地（グループの背景の上に浮かぶ、角の丸い面）
    func tile() -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
                Color.clear.overlay {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                            // 下の方だけ、ぼかした写真を重ねる（だんだん強くぼける）
                            .overlay {
                                image.resizable().scaledToFill()
                                    .blur(radius: 16, opaque: true)
                                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                                                 .init(color: .black, location: 0.8)],
                                                         startPoint: .top, endPoint: .bottom))
                            }
                            .transition(.opacity)
                    } placeholder: {
                        Color.clear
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
        .task(id: url) { tint = if let url { await AlbumTint.color(for: url) } else { nil } }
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
    /// 写真のカードの形（角を丸め、ミュージックアプリのカードと同じく細い縁を付ける）
    func cardShape(_ corner: CGFloat) -> some View {
        clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// 押している間だけ少し縮める
private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}
