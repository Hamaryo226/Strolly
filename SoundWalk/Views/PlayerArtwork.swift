import AVFoundation
import SwiftUI

/// 静止画と動画で同じ枠・輪郭・切り替えを使う、プレイヤーのジャケット。
struct PlayerArtwork: View {
    let url: URL?
    let playback: PlayerArtworkPlayback?
    let side: CGFloat
    var cornerRadius: CGFloat = 0
    /// 曲が変わったこと（ガラスの動き `ArtworkGlassTransition` で前のジャケットから入れ替える）
    var glassChange: ArtworkChange? = nil
    /// ガラスの動きを終えたとき（動画のジャケットは、そのあとで再生を始める）
    var onGlassFinished: ((Date) -> Void)? = nil
    /// 次の曲のジャケットを待っている間（前のジャケットの上に、スケルトンの光の帯を通す）
    var isLoading = false

    var body: some View {
        Artwork(url: url, size: side, cornerRadius: cornerRadius)
            .artworkGlassTransition(change: glassChange, side: side, cornerRadius: cornerRadius, onFinished: onGlassFinished)
            .overlay {
                if let playback, let player = playback.player {
                    PlayerArtworkMovie(player: player, playback: playback)
                        .id(ObjectIdentifier(player))
                        .opacity(playback.isMotionReady ? 1 : 0)
                        .animation(.easeInOut(duration: 0.45), value: playback.isMotionReady)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if isLoading {
                    ArtworkSkeleton(base: .black.opacity(0.12), highlight: 0.22)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isLoading)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("アルバムアートワーク")
            .accessibilityValue(playback?.isMotionReady == true ? "アニメーション" : "静止画")
            .accessibilityIdentifier("player.artwork")
    }
}

private struct PlayerArtworkMovie: View {
    let player: AVPlayer
    let playback: PlayerArtworkPlayback
    @State private var ready = false

    var body: some View {
        ZStack {
            // 向きやレイアウトが変わってAVPlayerLayerをつなぎ直す間も、同じ動画フレームを残す。
            if !ready { PlayerArtworkFrame(playback: playback) }
            PlayerArtworkVideoLayer(player: player) { ready = $0 }
                .opacity(ready ? 1 : 0)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// この小さなViewだけが15fpsのフレーム更新を監視する。プレイヤー全体は更新しない。
struct PlayerArtworkFrame: View {
    let playback: PlayerArtworkPlayback

    var body: some View {
        if let frame = playback.motionFrame {
            Image(uiImage: frame).resizable().scaledToFill()
        } else {
            Color.clear
        }
    }
}

private struct PlayerArtworkVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.bind(player, onReady: onReady)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) { view.bind(player, onReady: onReady) }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.unbind() }

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var observation: NSKeyValueObservation?
        private var onReady: ((Bool) -> Void)?
        private var bindingID = UUID()

        func bind(_ player: AVPlayer, onReady: @escaping (Bool) -> Void) {
            self.onReady = onReady
            guard videoLayer.player !== player else { return }
            observation = nil
            videoLayer.player = player
            videoLayer.videoGravity = .resizeAspectFill
            let bindingID = UUID()
            self.bindingID = bindingID
            observation = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                DispatchQueue.main.async {
                    guard let self, self.bindingID == bindingID else { return }
                    self.onReady?(ready)
                }
            }
        }

        func unbind() {
            observation = nil
            bindingID = UUID()
            onReady = nil
            videoLayer.player = nil
        }
    }
}
