import AVFoundation
import CoreImage
import SoundWalkCore
import SwiftUI

struct PhotoVideoLyric: Equatable {
    let line: LyricLine
    let styles: LyricGlyphStyles
    let opacity: Double
    let previous: LyricLine?
    let previousStyles: LyricGlyphStyles
    let transition: Double

    static func current(_ timeline: LyricPlaybackTimeline, at ms: Int) -> Self? {
        guard let index = timeline.lineIndex(at: ms) else { return nil }
        let lines = timeline.lines
        let line = lines[index]
        let nextLine = lines.dropFirst(index + 1).first
        let next = nextLine?.ms ?? Int.max
        let end = min(line.endMs ?? next, next)
        guard !line.isInterlude, ms < end else { return nil }
        func ease(_ value: Double) -> Double { let x = min(max(value, 0), 1); return x * x * (3 - 2 * x) }
        let duration = min(240, Double(end - line.ms) / 2)
        let transition = ease(Double(ms - line.ms) / max(1, duration))
        let previous = index > 0 ? lines[index - 1] : nil
        let outgoing = previous.flatMap { prior in
            !prior.isInterlude && (prior.endMs ?? line.ms) >= line.ms ? prior : nil
        }
        let continues = nextLine.map { !$0.isInterlude && $0.ms == end } ?? false
        let outgoingLine = transition < 1 ? outgoing : nil
        return Self(line: line, styles: timeline.glyphTiming(for: line).glyphs(heardMs: ms, active: true),
                    opacity: transition * (continues ? 1 : ease(Double(end - ms) / 150)),
                    previous: outgoingLine,
                    previousStyles: outgoingLine.map { timeline.glyphTiming(for: $0).glyphs(heardMs: ms, active: true) } ?? .uniform(.init()),
                    transition: transition)
    }
}

struct PhotoVideoLyricView: View {
    let lyric: PhotoVideoLyric
    let bright: Bool
    let format: ShareCardFormat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .leading) {
            if let previous = lyric.previous {
                text(previous, styles: lyric.previousStyles)
                    .opacity(1 - lyric.transition)
                    .offset(y: reduceMotion ? 0 : -14 * lyric.transition)
            }
            text(lyric.line, styles: lyric.styles)
                .opacity(lyric.opacity)
                .offset(y: reduceMotion ? 0 : 14 * (1 - lyric.transition))
        }
        .frame(height: format == .story ? 36 : 34)
        .clipped()
        .modifier(PhotoLyricContrast(inverted: bright))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lyric.line.text)
        .accessibilityIdentifier("photo.video.lyric")
    }

    private func text(_ line: LyricLine, styles: LyricGlyphStyles) -> some View {
        LyricSweepText(line: line, styles: styles)
            .font(.system(size: format == .story ? 21 : 19, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.45)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
    }
}

private struct PhotoLyricContrast: ViewModifier {
    let inverted: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if inverted { content.colorInvert() } else { content }
    }
}

/// 自前の時計で全フレームを描く。MusicKitの再生・シーク・音声セッションには触れない。
@MainActor
enum PhotoVideoExporter {
    struct Request {
        let item: PhotoShareItem
        let photo: UIImage
        let artwork: UIImage?
        let tint: Color
        let format: ShareCardFormat
        let clip: ShareVideoTiming.Clip
        let lyrics: LyricPlaybackTimeline?
        let motionURL: URL?
        let audioURL: URL?
        let audioOriginMs: Int
    }
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
    }
    private static let fps: Int32 = 30

    static func export(_ request: Request, folder: URL,
                       progress: @escaping @MainActor (Double, String) -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let silent = folder.appendingPathComponent("frames-\(UUID().uuidString).mp4")
        let final = folder.appendingPathComponent("Strolly-\(UUID().uuidString).mp4")
        var success = false
        defer {
            try? FileManager.default.removeItem(at: silent)
            if !success { try? FileManager.default.removeItem(at: final) }
        }
        // 音源の不足・保護は、長いフレーム描画に入る前に検出する。
        let audio = try await audioSegment(request)
        try await writeVideo(request, to: silent, progress: progress)
        if let audio {
            progress(0.92, "音声を合成中")
            try await mux(video: silent, audio: audio, durationMs: request.clip.durationMs, output: final)
        } else {
            try FileManager.default.moveItem(at: silent, to: final)
        }
        try Task.checkCancellation()
        success = true
        progress(1, "書き出し完了")
        return final
    }

    /// 書き出し用の描画・バッファを、音声を合成する前に解放する。
    private static func writeVideo(_ request: Request, to url: URL,
                                   progress: @MainActor (Double, String) -> Void) async throws {
        progress(0, "アートワークを準備中")
        let motion = try await MotionFrames.load(url: request.motionURL, seconds: Double(request.clip.durationMs) / 1000)
        try Task.checkCancellation()
        let bright = ShareTint.isBright(request.photo, bottom: 0.3)
        let card = PhotoShareCard(item: request.item, photo: request.photo, artwork: request.artwork,
                                  tint: request.tint, format: request.format, brightForeground: bright)
        guard let background = ShareCardRenderer.image(card.background, format: request.format) else {
            throw Failure.message("写真の背景を描画できませんでした。")
        }
        let size = CGSize(width: request.format.size.width * 3, height: request.format.size.height * 3)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoMaxKeyFrameIntervalKey: 30]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw Failure.message("この端末では動画を書き出せません。") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.message("動画の書き出しを開始できませんでした。") }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer { if !finished { writer.cancelWriting() } }
        guard let pool = adaptor.pixelBufferPool else { throw Failure.message("動画用のメモリを確保できませんでした。") }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        func renderFrame(artwork: UIImage?, lyric: PhotoVideoLyric?) throws -> CVPixelBuffer {
            try autoreleasepool {
                let frame = PhotoShareCard(item: request.item, photo: nil, artwork: artwork,
                                           tint: request.tint, format: request.format,
                                           renderedBackground: background, brightForeground: bright, lyric: lyric)
                guard let image = ShareCardRenderer.image(frame, format: request.format)?.cgImage else {
                    throw Failure.message("動画のフレームを描画できませんでした。")
                }
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                    throw Failure.message("動画用のメモリを確保できませんでした。")
                }
                try draw(image, in: buffer, size: size, colorSpace: colorSpace)
                return buffer
            }
        }
        // 同じジャケットと歌詞を続けて出す間は、書き換えずに直前のバッファを使う。
        var previousFrame: (artwork: UIImage?, lyric: PhotoVideoLyric?, buffer: CVPixelBuffer)?
        var nextProgressUpdate = ContinuousClock.now
        let count = Int(ceil(Double(request.clip.durationMs) / 1000 * Double(fps)))
        for index in 0..<count {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now + .seconds(15)
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw Failure.message("動画の描画が停止しました。もう一度お試しください。")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            let seconds = Double(index) / Double(fps)
            let artwork = motion?.image(at: seconds) ?? request.artwork
            let lyric = request.lyrics.flatMap { PhotoVideoLyric.current($0, at: request.clip.songMs(atVideoSeconds: seconds)) }
            let frameBuffer: CVPixelBuffer
            if let previousFrame, artwork === previousFrame.artwork, lyric == previousFrame.lyric {
                frameBuffer = previousFrame.buffer
            } else {
                previousFrame = nil
                frameBuffer = try renderFrame(artwork: artwork, lyric: lyric)
                previousFrame = (artwork, lyric, frameBuffer)
            }
            guard adaptor.append(frameBuffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
                throw Failure.message("動画のフレームを保存できませんでした。")
            }
            // エンコードが速い場合でも、進捗のために画面をフレームごとに更新しない。
            let now = ContinuousClock.now
            if index + 1 == count || now >= nextProgressUpdate {
                progress(0.1 + Double(index + 1) / Double(count) * 0.8, "動画を書き出し中")
                nextProgressUpdate = now + .milliseconds(50)
            }
            await Task.yield()
        }
        previousFrame = nil
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(request.clip.durationMs), timescale: 1000))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw Failure.message("動画を完成できませんでした。空き容量を確認してください。") }
        finished = true
        CVPixelBufferPoolFlush(pool, .excessBuffers)
    }

    private static func draw(_ image: CGImage, in buffer: CVPixelBuffer, size: CGSize,
                             colorSpace: CGColorSpace) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw Failure.message("動画のフレームを変換できませんでした。")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else {
            throw Failure.message("動画のフレームを変換できませんでした。")
        }
        context.draw(image, in: CGRect(origin: .zero, size: size))
    }

    private struct AudioSegment { let asset: AVURLAsset; let track: AVAssetTrack; let startMs: Int }
    private static func audioSegment(_ request: Request) async throws -> AudioSegment? {
        guard let url = request.audioURL else { return nil }
        let asset = AVURLAsset(url: url)
        guard try await !asset.load(.hasProtectedContent), try await asset.load(.isExportable),
              let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure.message("この音源は合成できません。保護されていない音源ファイルを選んでください。")
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, duration < Double(Int.max / 1000),
              let start = request.clip.audioStartMs(fileStartsAtSongMs: request.audioOriginMs, fileDurationMs: Int((duration * 1000).rounded())) else {
            throw Failure.message("選んだ音源に出力範囲が収まりません。動画の開始位置・長さ、または音源の先頭位置を調整してください。")
        }
        return AudioSegment(asset: asset, track: track, startMs: start)
    }
    private static func mux(video: URL, audio: AudioSegment, durationMs: Int, output: URL) async throws {
        let source = AVURLAsset(url: video)
        let composition = AVMutableComposition()
        let length = CMTime(value: Int64(durationMs), timescale: 1000)
        guard let videoTrack = try await source.loadTracks(withMediaType: .video).first,
              let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.message("音声と動画を合成できませんでした。")
        }
        try v.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: videoTrack, at: .zero)
        v.preferredTransform = try await videoTrack.load(.preferredTransform)
        try a.insertTimeRange(CMTimeRange(start: CMTime(value: Int64(audio.startMs), timescale: 1000), duration: length), of: audio.track, at: .zero)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure.message("音声の合成を開始できませんでした。")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await withTaskCancellationHandler {
            await export.export()
        } onCancel: { export.cancelExport() }
        try Task.checkCancellation()
        guard export.status == .completed else { throw Failure.message("音声の合成に失敗しました。音源ファイルを確認してください。") }
    }
}

/// 小さなジャケットの分だけをデコード。HLSはVideoOutputから1周分を収集し、出力時は独立時計で繰り返す。
@MainActor
private struct MotionFrames {
    let images: [(time: Double, image: UIImage)]
    let duration: Double
    func image(at seconds: Double) -> UIImage? {
        let time = seconds.truncatingRemainder(dividingBy: duration)
        var lower = 0
        var upper = images.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if images[middle].time <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard !images.isEmpty else { return nil }
        return images[max(lower - 1, 0)].image
    }
    static func load(url: URL?, seconds: Double) async throws -> Self? {
        guard let url else { return nil }
        let asset = AVURLAsset(url: url)
        guard try await !asset.load(.hasProtectedContent) else {
            throw PhotoVideoExporter.Failure.message("このアートワークは動画へ書き出せません。アニメーションをオフにしてください。")
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw PhotoVideoExporter.Failure.message("アートワークの長さを確認できませんでした。アニメーションをオフにして再試行できます。")
        }
        let needed = min(duration, seconds)
        var frames: [(time: Double, image: UIImage)] = []
        if url.isFileURL || url.pathExtension.lowercased() != "m3u8" {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 180)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
            // 時刻をまとめて渡し、近いフレームのデコードを AVFoundation に任せる。
            let times = (0..<Int(ceil(needed * 15))).map {
                CMTime(seconds: Double($0) / 15, preferredTimescale: 600)
            }
            frames.reserveCapacity(times.count)
            defer { generator.cancelAllCGImageGeneration() }
            try await withTaskCancellationHandler {
                for await result in generator.images(for: times) {
                    try Task.checkCancellation()
                    switch result {
                    case .success(let requestedTime, let image, _):
                        frames.append((requestedTime.seconds, UIImage(cgImage: image)))
                    case .failure(_, let error):
                        throw error
                    }
                }
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
            try Task.checkCancellation()
            guard frames.count == times.count else {
                throw PhotoVideoExporter.Failure.message("アートワークの映像をすべて読み取れませんでした。")
            }
        } else {
            let item = AVPlayerItem(asset: asset)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.volume = 0
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.actionAtItemEnd = .pause
            defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
            let deadline = Date().addingTimeInterval(needed + 30)
            let context = CIContext(options: [.cacheIntermediates: false])
            player.play()
            while Date() < deadline {
                try Task.checkCancellation()
                guard item.status != .failed else { throw PhotoVideoExporter.Failure.message("動画アートワークを読み込めませんでした。アニメーションをオフにして再試行できます。") }
                let time = player.currentTime()
                let position = time.seconds
                if position.isFinite, let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                    let source = CIImage(cvPixelBuffer: buffer)
                    let scale = 180 / max(source.extent.width, source.extent.height)
                    let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    if let image = context.createCGImage(small, from: small.extent) { frames.append((max(0, position), UIImage(cgImage: image))) }
                }
                if position >= needed - 1 / 30 { break }
                try await Task.sleep(for: .milliseconds(66))
            }
            guard let last = frames.last, last.time >= needed - 0.25 else {
                throw PhotoVideoExporter.Failure.message("動画アートワークの準備が完了しませんでした。再試行するか、アニメーションをオフにしてください。")
            }
        }
        guard !frames.isEmpty else { throw PhotoVideoExporter.Failure.message("アートワークの映像を読み取れませんでした。") }
        frames.sort { $0.time < $1.time }
        return Self(images: frames, duration: duration)
    }
}
