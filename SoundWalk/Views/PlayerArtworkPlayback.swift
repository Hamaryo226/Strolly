import AVFoundation
import CoreImage
import Observation
import UIKit

/// プレイヤー内で動画を1回だけデコードし、背景・反射には小さい同一フレームを共有する。
/// 主役の動画はAVPlayerLayerで描画する。周囲の色の更新だけを15fps / 最大384pxに制限する。
@MainActor @Observable
final class PlayerArtworkPlayback {
    private(set) var player: AVQueuePlayer?
    private(set) var motionFrame: UIImage?
    private(set) var isMotionReady = false
    private(set) var trackID = ""
    private(set) var movieURL: URL?
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var playing = false
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var outputItem: AVPlayerItem?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var isRenderingFrame = false
    @ObservationIgnored private var frameGeneration: UInt64 = 0
    @ObservationIgnored private var frameRenderer: FrameRenderer?
    private nonisolated static let renderQueue = DispatchQueue(label: "com.soundwalk.artwork-frame", qos: .userInitiated)
    private let framePixelLimit: CGFloat
    private let preferredVideoResolution: CGFloat

    init(framePixelLimit: CGFloat = 384, preferredVideoResolution: CGFloat = 1080) {
        self.framePixelLimit = framePixelLimit
        self.preferredVideoResolution = preferredVideoResolution
    }

    func configure(trackID: String, videoURL: URL?, isPlaying: Bool) {
        let changed = self.trackID != trackID || movieURL != videoURL
        if changed {
            stopVideo()
            self.trackID = trackID
            movieURL = videoURL
            failed = false
        }
        playing = isPlaying
        guard let videoURL, !failed else { return }
        if player == nil {
            let queue = AVQueuePlayer()
            queue.isMuted = true
            queue.volume = 0
            queue.allowsExternalPlayback = false
            queue.preventsDisplaySleepDuringVideoPlayback = false
            queue.audiovisualBackgroundPlaybackPolicy = .pauses
            let item = AVPlayerItem(url: videoURL)
            item.preferredPeakBitRate = 2_000_000
            item.preferredMaximumResolution = CGSize(width: preferredVideoResolution, height: preferredVideoResolution)
            looper = AVPlayerLooper(player: queue, templateItem: item)
            player = queue
            itemObservation = queue.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.attachOutput() }
            }
            failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                                     object: nil, queue: .main) { [weak self] note in
                // queue: .main が保証する同期コールバックとして扱う。
                MainActor.assumeIsolated {
                    guard let self, let item = note.object as? AVPlayerItem, item === self.player?.currentItem else { return }
                    self.fail()
                }
            }
            let proxy = ArtworkDisplayLinkTarget(owner: self)
            let link = CADisplayLink(target: proxy, selector: #selector(ArtworkDisplayLinkTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 15, preferred: 15)
            link.add(to: .main, forMode: .common)
            displayLink = link
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, !self.isMotionReady else { return }
                self.fail()
            }
        }
        updatePlayback()
    }

    private func attachOutput() {
        guard let item = player?.currentItem, item !== outputItem else { return }
        if let output { outputItem?.remove(output) }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.suppressesPlayerRendering = false
        item.add(output)
        outputItem = item
        self.output = output
        frameGeneration &+= 1
    }

    fileprivate func sampleFrame() {
        // 変換中は次の描画時刻を待つ。動画を切り替えたときも古いフレームを並べない。
        guard !isRenderingFrame else { return }
        attachOutput()
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        let sample = VideoFrame(buffer: buffer)
        let generation = frameGeneration
        let renderer = frameRenderer ?? FrameRenderer(pixelLimit: framePixelLimit)
        frameRenderer = renderer
        isRenderingFrame = true
        Self.renderQueue.async { [weak self] in
            let frame = renderer.image(for: sample)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isRenderingFrame = false
                guard self.frameGeneration == generation, let frame else { return }
                self.showFrame(frame)
            }
        }
    }

    // AVPlayerItemVideoOutput から得たバッファを保持し、描画キューで読み取り専用に使う。
    private struct VideoFrame: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    /// CIContext の作成と再利用は描画キューだけで行う。
    private final class FrameRenderer: @unchecked Sendable {
        private lazy var context = CIContext(options: [.cacheIntermediates: false])
        private let pixelLimit: CGFloat

        init(pixelLimit: CGFloat) { self.pixelLimit = pixelLimit }

        func image(for frame: VideoFrame) -> CGImage? {
            autoreleasepool {
                let image = CIImage(cvPixelBuffer: frame.buffer)
                let scale = min(1, pixelLimit / max(image.extent.width, image.extent.height))
                let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                return context.createCGImage(small, from: small.extent)
            }
        }
    }

    private func showFrame(_ frame: CGImage) {
        motionFrame = UIImage(cgImage: frame)
        if !isMotionReady {
            isMotionReady = true
            timeout?.cancel()
            updatePlayback()
        }
    }

    private func updatePlayback() {
        // 停止中に開いたときも最初の1フレームだけ準備する。
        let runs = playing || !isMotionReady
        displayLink?.isPaused = !runs
        if runs { player?.play() } else { player?.pause() }
    }

    private func fail() {
        stopVideo()
        failed = true
    }

    func stop() {
        stopVideo()
        frameRenderer = nil
        trackID = ""
        movieURL = nil
        failed = false
    }

    private func stopVideo() {
        frameGeneration &+= 1
        timeout?.cancel()
        timeout = nil
        displayLink?.invalidate()
        displayLink = nil
        itemObservation = nil
        if let output { outputItem?.remove(output) }
        output = nil
        outputItem = nil
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        failureObserver = nil
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player = nil
        isMotionReady = false
        motionFrame = nil
    }
}

@MainActor
private final class ArtworkDisplayLinkTarget: NSObject {
    weak var owner: PlayerArtworkPlayback?
    init(owner: PlayerArtworkPlayback) { self.owner = owner }
    @objc func tick() { owner?.sampleFrame() }
}
