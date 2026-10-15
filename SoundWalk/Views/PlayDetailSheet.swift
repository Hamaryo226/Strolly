import SoundWalkCore
import SwiftUI

/// 曲詳細。シークバーを動かすと、その瞬間にいた地点にマップ上のピンが移動する。
/// マップ上で選択中のルートをタップすると、逆にシークバーがその地点の曲内位置に合う（MapScreen側で処理）。
struct PlayDetailSheet: View {
    let overlay: PlayOverlay
    @Binding var scrubMs: Double

    private var duration: Double { Double(max(overlay.durationMs, 1)) }
    /// 一時停止した曲内位置
    private var pausePositions: [Int] { overlay.route.segments.dropLast().map(\.songEndMs) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            VStack(spacing: 4) {
                ZStack(alignment: .top) {
                    Slider(value: $scrubMs, in: 0...duration)
                        .tint(overlay.color)
                    pauseTicks
                }
                HStack {
                    Text(TimeText.songPosition(Int(scrubMs)))
                    Spacer()
                    Text(TimeText.songPosition(overlay.durationMs))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            details
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }

    private var header: some View {
        HStack(spacing: 12) {
            AsyncImage(url: overlay.artworkURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                overlay.color.opacity(0.25)
                    .overlay(Image(systemName: "music.note").foregroundStyle(overlay.color))
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: SpotifyBrand.artworkCornerRadius))

            VStack(alignment: .leading, spacing: 2) {
                // 省略表示しても長押しで全文を確認できるようにする（ガイドライン）
                Text(overlay.title).font(.headline).lineLimit(1)
                    .contextMenu { Text(overlay.title) }
                Text(overlay.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    .contextMenu { Text(overlay.artist) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                SpotifyTrackLink(trackID: overlay.trackID)
                roadMatchBadge
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    /// 道沿い補正の状態
    @ViewBuilder
    private var roadMatchBadge: some View {
        switch overlay.roadMatch {
        case .matched?:
            Label("道沿い", systemImage: "road.lanes")
        case .partial?:
            Label("一部道沿い", systemImage: "road.lanes")
        case .none where RoadMatchingSettings.isEnabled:
            Label("補正中", systemImage: "hourglass")
        default:
            EmptyView()
        }
    }

    /// シークバーの上に一時停止した位置の目印を置く
    private var pauseTicks: some View {
        GeometryReader { geo in
            ForEach(pausePositions, id: \.self) { ms in
                Image(systemName: "pause.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.secondary)
                    .position(x: thumbInset + (geo.size.width - thumbInset * 2) * CGFloat(Double(ms) / duration),
                              y: -4)
            }
        }
        .allowsHitTesting(false)
    }

    /// Sliderのつまみの半径ぶん、トラックの両端が内側に入る
    private var thumbInset: CGFloat { 14 }

    private var details: some View {
        HStack(spacing: 14) {
            Label("\(TimeText.clock(overlay.startedAt))〜\(TimeText.clock(overlay.endedAt))", systemImage: "clock")
            Label(TimeText.distance(overlay.route.distanceMeters), systemImage: "figure.walk")
            if !pausePositions.isEmpty {
                Label("一時停止\(pausePositions.count)回", systemImage: "pause.circle")
            }
            if overlay.route.hasApproximateEdges {
                Image(systemName: "location.slash")
                    .help("開始・終了地点の一部は近くの位置情報で代用しています")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }
}
