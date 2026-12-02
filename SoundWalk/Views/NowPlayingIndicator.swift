import SoundWalkCore
import SwiftUI

/// 再生中の印。iPhone の Dynamic Island に出る再生中の表示と同じく、角の丸い細い棒がいくつか並び、
/// 音に合わせるように高さを変えて弾む（棒ごとに速さと動きを変え、そろって動かないようにする）。
/// 一時停止中は低い所で止める。視差効果を減らす設定のときは動かさない
struct NowPlayingIndicator: View {
    var isPlaying: Bool
    var color: Color = .white
    /// 全体の高さ（棒の太さと間隔はこれに合わせる）
    var height: CGFloat = 14
    var isVisible = true

    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isAppPageActive) private var isTabActive
    @Environment(\.isExpandedPlayerPresented) private var isPlayerPresented

    /// 棒ごとの動き: 2つの揺れを重ねて、決まった周期に見えないようにする（周期は秒）
    private static let bars: [(slow: Double, fast: Double, phase: Double, rest: CGFloat)] = [
        (1.10, 0.47, 0.0, 0.35),
        (0.83, 0.39, 1.7, 0.55),
        (1.27, 0.53, 3.1, 0.45),
        (0.95, 0.43, 4.6, 0.30),
    ]

    var body: some View {
        let animate = isPlaying && isVisible && isTabActive && !isPlayerPresented && scenePhase == .active && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: height * 0.16) {
                ForEach(Self.bars.indices, id: \.self) { k in
                    Capsule()
                        .fill(color)
                        .frame(width: height * 0.19, height: height * level(k, at: t, animate: animate))
                }
            }
            .frame(height: height)
        }
        .animation(.easeOut(duration: 0.3), value: isPlaying)
        .accessibilityElement()
        .accessibilityLabel(isPlaying ? "再生中" : "一時停止中")
    }

    /// 棒の高さ（全体の高さに対する割合）
    private func level(_ k: Int, at t: TimeInterval, animate: Bool) -> CGFloat {
        let bar = Self.bars[k]
        guard animate else { return isPlaying ? 0.6 : 0.25 + bar.rest * 0.15 }
        let slow = sin(t * 2 * .pi / bar.slow + bar.phase)
        let fast = sin(t * 2 * .pi / bar.fast + bar.phase * 1.9)
        let value = 0.55 + 0.3 * slow + 0.15 * fast   // 0.1〜1.0
        return CGFloat(min(max(value, 0.18), 1))
    }
}

extension NowPlaying {
    /// 一覧の曲が、今鳴っている曲か。ID が同じか、ID が違っても（ライブラリの曲とカタログの曲、
    /// 別のプレイリストに入った同じ曲など）曲名とアーティスト名が同じなら同じ曲とみなす
    func isSameSong(id: String, title: String? = nil, artist: String? = nil) -> Bool {
        if track.id == id { return true }
        guard let title, let artist, !title.isEmpty, !artist.isEmpty else { return false }
        return track.title.compare(title, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            && track.artist.compare(artist, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }
}

/// 一覧の曲の2行目。今鳴っている曲でも「再生中」の文字は付けない（今の曲は、ジャケットや番号の所の弾む棒で分かる。
/// ミュージックアプリと同じ）。呼ぶ所をそろえるため、引数はそのまま残す
enum NowPlayingText {
    static func subtitle(_ rest: String?, isCurrent: Bool, isPlaying: Bool, color: Color) -> Text {
        Text(rest ?? "")
    }
}
