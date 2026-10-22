import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// ホーム。アプリの今の様子を、大きさの違うタイルを組み合わせた並び（弁当グリッド）で手短に見せる:
/// - 再生中の曲（タップでプレイヤー）
/// - 今日の足跡の小さな地図（タップで地図のページ）・今日記録した曲数・歩いた距離
/// - 最近記録した曲（タップで地図のページ）
/// - 今週いちばん聴いたアーティスト・Apple Music（タップで Apple Music のページ）
struct HomeBentoView: View {
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showAppPage) private var showAppPage
    @Environment(\.zoomToAppPage) private var zoomToAppPage
    /// タップしたタイルの枠（画面全体の座標）。移る先のページをここから広げる
    @State private var tileFrames: [String: CGRect] = [:]
    @Query(filter: #Predicate<TrackPlayRecord> { $0.statusRaw == "processed" },
           sort: \TrackPlayRecord.observedAt, order: .reverse)
    private var plays: [TrackPlayRecord]

    private static let spacing: CGFloat = 12
    private static let corner: CGFloat = 22

    private var coordinator: RecordingCoordinator { model.coordinator }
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
                .frame(height: 150)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Footnote")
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames["nowPlaying"] = $0 }
    }

    /// 今日の足跡の小さな地図（触っても動かない。タップで地図のページへ）
    private var mapTile: some View {
        Button { open(.map, from: "map") } label: {
            ZStack(alignment: .topLeading) {
                Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: []) {
                    UserAnnotation()
                    ForEach(coordinator.trail.indices, id: \.self) { index in
                        MapPolyline(coordinates: coordinator.trail[index])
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames["map"] = $0 }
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
        Button { open(.map, from: "recent") } label: {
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
        .accessibilityHint("地図のページへ")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames["recent"] = $0 }
    }

    /// 今週いちばん聴いたアーティスト
    private var topArtistTile: some View {
        let top = topArtist
        return VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "crown.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Spacer(minLength: 0)
            Text("今週よく聴いた")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(top?.name ?? "まだありません")
                .font(.headline)
                .lineLimit(2)
            if let top {
                Text("\(top.count)曲")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
        .accessibilityElement(children: .combine)
    }

    /// Apple Music のページへ（公式のアイコンを添える）
    private var appleMusicTile: some View {
        Button { open(.music, from: "appleMusic") } label: {
            VStack(alignment: .leading, spacing: 4) {
                AppleMusicMark(size: 34)
                    .padding(3.4)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Text("Apple Music")
                    .font(.headline)
                Text("おすすめ・検索")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel("Apple Music")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames["appleMusic"] = $0 }
        .accessibilityHint("Apple Musicのページへ")
    }

    // MARK: - 移る

    /// タイルから広げてページを移る（枠が分からなければ、横に送って移る）
    private func open(_ page: AppPage, from tile: String) {
        if let frame = tileFrames[tile], let zoomToAppPage {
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

    private var topArtist: (name: String, count: Int)? {
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let counts = Dictionary(grouping: plays.prefix { $0.observedAt >= weekAgo }, by: \.artist).mapValues(\.count)
        return counts.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }
}

private extension View {
    /// タイルの下地（グループの背景の上に浮かぶ、角の丸い面）
    func tile() -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
