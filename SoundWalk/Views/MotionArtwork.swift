import AVFoundation
import SwiftUI

/// 最初の動画フレームが出るまでは静止画。失敗・省電力・視差効果を減らす設定では静止画に戻る。
struct MotionArtwork: View {
    let artworkURL: URL?
    let videoURL: URL?
    let side: CGFloat
    var cornerRadius: CGFloat = 0
    var isPlaying = true
    var onVideoReady: (Bool) -> Void = { _ in }
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Artwork(url: artworkURL, size: side, cornerRadius: cornerRadius)
            .overlay {
                if let videoURL, !reduceMotion, !lowPower, phase == .active {
                    ReadyMotionVideo(url: videoURL, isPlaying: isPlaying, onReady: onVideoReady)
                        .id(videoURL)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}

private struct ReadyMotionVideo: View {
    let url: URL
    let isPlaying: Bool
    let onReady: (Bool) -> Void
    @State private var ready = false

    var body: some View {
        MotionVideoSurface(url: url, isPlaying: isPlaying) { ready = $0; onReady($0) }
            .opacity(ready ? 1 : 0)
            .animation(.easeInOut(duration: 0.35), value: ready)
            .onDisappear { onReady(false) }
    }
}

private struct MotionVideoSurface: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.configure(url: url, playing: isPlaying, onReady: onReady)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.configure(url: url, playing: isPlaying, onReady: onReady)
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var observation: NSKeyValueObservation?
        private var failureObserver: NSObjectProtocol?
        private var timeout: Task<Void, Never>?
        private var currentURL: URL?
        private var onReady: ((Bool) -> Void)?
        private var failed = false

        func configure(url: URL, playing: Bool, onReady: @escaping (Bool) -> Void) {
            self.onReady = onReady
            if currentURL != url {
                stop()
                self.onReady = onReady
                currentURL = url
                failed = false
                let player = AVQueuePlayer()
                player.isMuted = true
                player.volume = 0
                player.allowsExternalPlayback = false
                player.preventsDisplaySleepDuringVideoPlayback = false
                player.audiovisualBackgroundPlaybackPolicy = .pauses
                let item = AVPlayerItem(url: url)
                item.preferredPeakBitRate = 2_000_000
                item.preferredMaximumResolution = CGSize(width: 1080, height: 1080)
                looper = AVPlayerLooper(player: player, templateItem: item)
                self.player = player
                videoLayer.videoGravity = .resizeAspectFill
                videoLayer.player = player
                observation = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                    let ready = layer.isReadyForDisplay
                    DispatchQueue.main.async {
                        guard let self, self.currentURL == url, !self.failed else { return }
                        if ready { self.timeout?.cancel() }
                        self.onReady?(ready)
                    }
                }
                failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                                         object: nil, queue: .main) { [weak self] notification in
                    guard let self, let item = notification.object as? AVPlayerItem,
                          self.player?.items().contains(where: { $0 === item }) == true else { return }
                    self.fail()
                }
                timeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let self, self.currentURL == url else { return }
                    if !self.videoLayer.isReadyForDisplay { self.fail() }
                }
            }
            guard !failed else { return }
            if playing { player?.play() } else { player?.pause() }
        }

        private func fail() {
            failed = true
            player?.pause()
            onReady?(false)
        }

        func stop() {
            timeout?.cancel()
            timeout = nil
            observation = nil
            if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
            failureObserver = nil
            player?.pause()
            looper?.disableLooping()
            looper = nil
            videoLayer.player = nil
            player = nil
            currentURL = nil
            onReady = nil
        }
    }
}
