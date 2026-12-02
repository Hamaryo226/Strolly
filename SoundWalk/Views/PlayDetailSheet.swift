import SoundWalkCore
import SwiftUI

struct PlayDetailFacts: Sendable {
    let distanceMeters: Double
    let pausePositions: [Int]
    let hasUnknownStretch: Bool
    let hasApproximateEdges: Bool

    init(route: PlayRoute) {
        distanceMeters = route.distanceMeters
        pausePositions = route.segments.dropLast().map(\.songEndMs)
        hasUnknownStretch = route.unknownStretchCount > 0
        hasApproximateEdges = route.hasApproximateEdges
    }
}

/// 曲詳細。シークバーを動かすと、その瞬間にいた地点にマップ上のピンが移動する。
/// マップ上で選択中のルートをタップすると、逆にシークバーがその地点の曲内位置に合う（MapScreen側で処理）。
/// まとまりから開いたときは、下の点（1曲で1つ）でまとまりの中の曲を切り替えられる。
struct PlayDetailSheet: View {
    let overlay: PlayOverlay
    let facts: PlayDetailFacts
    @Binding var scrubMs: Double
    /// まとまりから開いたときの、まとまりの曲（再生した順）。1曲だけなら点は出さない
    let siblings: MapClusterItems?
    let measuring: Bool
    let onSwitch: (UUID) -> Void

    private var duration: Double { Double(max(overlay.durationMs, 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 曲を切り替えたときは、ぼかしながら入れ替える
            header
                .id(overlay.id)
                .transition(.blurReplace)
            // その場で聴いた曲（移動がない）は、どこを動かしても同じ地点なのでシークバーを出さない
            if overlay.hasMovement {
                seekBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            details
                .id(overlay.id)
                .transition(.blurReplace)
            if let siblings, siblings.overlays.count > 1 {
                PageDots(count: siblings.overlays.count, current: Binding(
                    get: { siblings.indices[overlay.id] ?? 0 },
                    set: { onSwitch(siblings.overlays[$0].id) }))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .animation(measuring ? nil : .snappy(duration: 0.25), value: overlay.id)
    }

    private var seekBar: some View {
        VStack(spacing: 4) {
            // 目印は重ねるだけ（GeometryReader を並べると高さいっぱいに広がって余白ができる）
            Slider(value: $scrubMs, in: 0...duration)
                .tint(overlay.color)
                .overlay(alignment: .top) { pauseTicks }
            HStack {
                Text(TimeText.songPosition(Int(scrubMs)))
                Spacer()
                Text(TimeText.songPosition(overlay.durationMs))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if measuring {
                    Color.clear
                } else {
                    SizedArtworkImage(url: overlay.artworkURL) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else {
                            overlay.color.opacity(0.25)
                                .overlay(Image(systemName: "music.note").foregroundStyle(overlay.color))
                        }
                    }
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: ArtworkStyle.cornerRadius))

            VStack(alignment: .leading, spacing: 2) {
                // 省略表示しても長押しで全文を確認できるようにする（ガイドライン）
                Text(overlay.title).font(.headline).lineLimit(1)
                    .contextMenu { Text(overlay.title) }
                Text(overlay.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    .contextMenu { Text(overlay.artist) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                AppleMusicLink(trackID: overlay.trackID)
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
        if overlay.hasRail {
            Label("電車・線路沿い", systemImage: "tram.fill")
                .help("電車に乗っていた区間を線路に合わせました。線路のデータは国土数値情報（鉄道データ）（国土交通省）を加工して作成")
        } else {
            roadOnlyBadge
        }
    }

    @ViewBuilder
    private var roadOnlyBadge: some View {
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
            ForEach(facts.pausePositions, id: \.self) { ms in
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
            Label(TimeText.distance(facts.distanceMeters), systemImage: "figure.walk")
            if overlay.isEstimated {
                Label("推定", systemImage: "clock.arrow.circlepath")
                    .help("アプリが止まっていた間の曲を、再生履歴から補いました。シーク・スキップは確かめていません")
            }
            if overlay.isRecovered {
                Label("途切れを補完", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .help("再生の途中で通信が切れたかアプリが止まった曲を、再生履歴で最後まで聴いたと確かめました。途切れた間のルートは前後の位置をつないでいます")
            }
            if !facts.pausePositions.isEmpty {
                Label("一時停止\(facts.pausePositions.count)回", systemImage: "pause.circle")
            }
            if facts.hasUnknownStretch {
                Label("一部位置不明", systemImage: "building.2")
                    .help("建物の中や地下などで位置が届かなかった区間は、前後の地点とその間の時間から、いちばんありそうな道でつないでいます（道が見つからないときは直線）")
            }
            if facts.hasApproximateEdges {
                Image(systemName: "location.slash")
                    .help("開始・終了地点の一部は近くの位置情報で代用しています")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }
}
