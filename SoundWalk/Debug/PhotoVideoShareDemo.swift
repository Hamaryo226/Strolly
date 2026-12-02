#if DEBUG
import AVFoundation
import SoundWalkCore
import SwiftUI

/// 自作TTML・無音の見本動画・合成した確認音で、ファイル出力そのものを検証する。
@MainActor
enum PhotoVideoShareDemo {
    nonisolated static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--photo-video-demo") }
    static let lines = LyricsService.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word"><body dur="12s"><div>
    <p begin="2s" end="5s"><span begin="2s" end="2.8s">写真と </span><span begin="2.8s" end="4s">音楽で </span><span begin="4s" end="5s">歩こう</span></p>
    <p begin="5s" end="7s">ここは行ごとの同期</p>
    <p begin="7s" end="10s"><span begin="7s" end="8.5s">また </span><span begin="8.5s" end="10s">歩こう</span></p>
    </div></body></tt>
    """) ?? []
    static var motion: URL? { Bundle.main.url(forResource: "ResearchMotion", withExtension: "mp4") }
    static var photo: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 720, height: 1280)).image { context in
            UIColor(red: 0.13, green: 0.3, blue: 0.42, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 720, height: 1280))
            UIColor(red: 0.35, green: 0.58, blue: 0.48, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 600, width: 720, height: 680))
            let path = UIBezierPath(); path.move(to: CGPoint(x: 270, y: 1280)); path.addLine(to: CGPoint(x: 360, y: 600)); path.addLine(to: CGPoint(x: 450, y: 1280)); path.close()
            UIColor(red: 0.62, green: 0.62, blue: 0.48, alpha: 1).setFill(); path.fill()
            ("動画共有の確認用写真" as NSString).draw(at: CGPoint(x: 70, y: 180), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 42), .foregroundColor: UIColor.white])
        }
    }
    static var item: PhotoShareItem {
        PhotoShareItem(photoID: "video-demo", takenAt: Date(timeIntervalSince1970: 1_793_154_600),
                       song: .song(id: "demo-video", title: "散歩の映像", artist: "自作の確認用素材", album: nil, artworkURL: nil),
                       songPositionMs: 2000, songDurationMs: 12_000)
    }
    static func audio(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("test-tone.wav")
        let rate = 48_000, frames = rate * 12
        var data = Data()
        func text(_ string: String) { data.append(contentsOf: string.utf8) }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(UInt32(36 + frames * 2)); text("WAVEfmt "); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16); text("data"); u32(UInt32(frames * 2))
        for index in 0..<frames {
            let t = Double(index) / Double(rate)
            let value = Int16(sin(t * 2 * .pi * 440) * 1600)
            u16(UInt16(bitPattern: value))
        }
        try data.write(to: url)
        return url
    }
    static func run() async {
        guard isEnabled else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoVideoDemo", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = try audio(in: folder)
            let cover = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 180)).image { c in UIColor.systemPink.setFill(); c.fill(CGRect(x: 0, y: 0, width: 180, height: 180)) }
            var report: [[String: Any]] = []
            if ProcessInfo.processInfo.arguments.contains("--photo-audio-import-check") {
                try await verifyAudioImport(audio, in: folder)
                report.append(["audioImportLatestAndCleanup":true])
            }
            let timeline = LyricPlaybackTimeline(lines: lines)
            let before = PhotoVideoLyric.current(timeline, at: 4999)
            let boundary = PhotoVideoLyric.current(timeline, at: 5000)
            let middle = PhotoVideoLyric.current(timeline, at: 5120)
            let after = PhotoVideoLyric.current(timeline, at: 5240)
            let gap = LyricPlaybackTimeline(lines: [LyricLine(id: 0, ms: 2000, text: "前の行", endMs: 4500),
                                                    LyricLine(id: 1, ms: 5000, text: "次の行", endMs: 7000)])
            let interlude = LyricPlaybackTimeline(lines: [LyricLine(id: 0, ms: 2000, text: "前の行", endMs: 4500),
                                                          LyricLine(id: 1, ms: 4500, text: "", endMs: 5000),
                                                          LyricLine(id: 2, ms: 5000, text: "次の行", endMs: 7000)])
            guard before?.line.ms == 2000, (before?.opacity ?? 0) > 0.99,
                  boundary?.line.ms == 5000, boundary?.previous?.ms == 2000,
                  boundary?.transition == 0, abs((middle?.transition ?? 0) - 0.5) < 0.001,
                  middle?.previous?.ms == 2000, after?.previous == nil, after?.opacity == 1,
                  PhotoVideoLyric.current(timeline, at: 5500) == PhotoVideoLyric.current(timeline, at: 5533),
                  PhotoVideoLyric.current(timeline, at: 2250) != PhotoVideoLyric.current(timeline, at: 2283),
                  PhotoVideoLyric.current(gap, at: 4750) == nil,
                  PhotoVideoLyric.current(gap, at: 5120)?.previous == nil,
                  PhotoVideoLyric.current(interlude, at: 4750) == nil,
                  PhotoVideoLyric.current(interlude, at: 5120)?.previous == nil else {
                throw PhotoVideoExporter.Failure.message("歌詞の行遷移の検証に失敗しました。")
            }
            report.append(["lyricTransition":true, "gapAndInterlude":true, "transitionDurationMs":240])
            let remote = ProcessInfo.processInfo.arguments.firstIndex(of: "--photo-video-demo-hls").flatMap { index in
                let args = ProcessInfo.processInfo.arguments
                return index + 1 < args.count ? URL(string: args[index + 1]) : nil
            }
            for format in ShareCardFormat.allCases {
                let request = PhotoVideoExporter.Request(item: item, photo: photo, artwork: cover, tint: .pink, format: format,
                    clip: ShareVideoTiming.Clip(startMs: 2000, durationMs: 8000, songDurationMs: 12_000), lyrics: timeline,
                    motionURL: remote ?? motion, audioURL: audio, audioOriginMs: 0)
                var frameProgressUpdates = 0
                let url = try await PhotoVideoExporter.export(request, folder: folder) { _, message in
                    if message == "動画を書き出し中" { frameProgressUpdates += 1 }
                }
                let target = folder.appendingPathComponent("\(format.rawValue).mp4")
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: url, to: target)
                let asset = AVURLAsset(url: target)
                let duration = try await asset.load(.duration).seconds
                let v = try await asset.loadTracks(withMediaType: .video).first!
                let size = try await v.load(.naturalSize)
                let audioCount = try await asset.loadTracks(withMediaType: .audio).count
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                for time in [0.7, 1.5, 2.967, 3.0, 3.133, 3.267, 3.5, 4.7, 5.0, 5.133, 5.267, 5.5] {
                    let frame = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
                    try UIImage(cgImage: frame.image).pngData()?.write(to: folder.appendingPathComponent("\(format.rawValue)-\(time).png"))
                }
                report.append(["format":format.rawValue, "duration":duration, "width":size.width, "height":size.height, "audioTracks":audioCount,
                               "frameProgressUpdates":frameProgressUpdates,
                               "wordTimedLines":lines.filter(\.hasWordTiming).count, "lineTimedLines":lines.filter { !$0.isInterlude && !$0.hasWordTiming }.count])
            }
            // 失敗時に完成動画を残さず、音源不足を明確に返すことを確認する。
            do {
                let request = PhotoVideoExporter.Request(item: item, photo: photo, artwork: cover, tint: .pink, format: .square,
                    clip: ShareVideoTiming.Clip(startMs: 9000, durationMs: 8000, songDurationMs: nil), lyrics: nil, motionURL: nil,
                    audioURL: audio, audioOriginMs: 0)
                _ = try await PhotoVideoExporter.export(request, folder: folder) { _, _ in }
                report.append(["audioRangeRejected":false])
            } catch { report.append(["audioRangeRejected":true]) }
            let silentRequest = PhotoVideoExporter.Request(item: item, photo: photo, artwork: cover, tint: .pink, format: .square,
                clip: ShareVideoTiming.Clip(startMs: 0, durationMs: 2000, songDurationMs: nil), lyrics: nil, motionURL: nil,
                audioURL: nil, audioOriginMs: 0)
            let silentURL = try await PhotoVideoExporter.export(silentRequest, folder: folder) { _, _ in }
            let silentAsset = AVURLAsset(url: silentURL)
            let silentCount = try await silentAsset.loadTracks(withMediaType: .audio).count
            guard let track = try await silentAsset.loadTracks(withMediaType: .video).first else {
                throw PhotoVideoExporter.Failure.message("静止画動画の映像トラックがありません。")
            }
            let reader = try AVAssetReader(asset: silentAsset)
            let video = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(video)
            guard reader.startReading() else { throw reader.error ?? PhotoVideoExporter.Failure.message("静止画動画を読み取れませんでした。") }
            var frames = 0
            while let sample = video.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
            guard reader.status == .completed, frames == 60, silentCount == 0 else {
                throw PhotoVideoExporter.Failure.message("静止画動画のフレーム数または音声に誤りがあります。")
            }
            report.append(["silentAudioTracks":silentCount, "silentVideoFrames":frames])
            try FileManager.default.removeItem(at: silentURL)
            var cancellable: Task<URL, Error>?
            cancellable = Task {
                try await PhotoVideoExporter.export(silentRequest, folder: folder) { progress, _ in
                    if progress > 0.3 { cancellable?.cancel() }
                }
            }
            do { _ = try await cancellable!.value; report.append(["cancelled":false]) }
            catch is CancellationError { report.append(["cancelled":true]) }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("frames-") }
            report.append(["partialVideoFiles":remaining.count])
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("report.json"))
            print("PhotoVideoDemo: completed")
            ShareSheetPresenter.present { close in PhotoShareView(item: item, onClose: close, preloaded: photo, videoDemo: true) }
            if ProcessInfo.processInfo.arguments.contains("--photo-video-demo-share") {
                try? await Task.sleep(for: .seconds(1))
                ActivityShare.present(video: folder.appendingPathComponent("story.mp4"), title: item.shareTitle, url: nil)
            }
        } catch {
            try? Data("export failed: \(error.localizedDescription)".utf8).write(to: folder.appendingPathComponent("failure.txt"))
            print("PhotoVideoDemo: failed")
        }
    }

    private static func verifyAudioImport(_ audio: URL, in folder: URL) async throws {
        let share = PhotoVideoShare()
        defer { share.stop() }
        let newer = folder.appendingPathComponent("replacement-\(UUID().uuidString).wav")
        let invalid = folder.appendingPathComponent("invalid-\(UUID().uuidString).wav")
        defer {
            try? FileManager.default.removeItem(at: newer)
            try? FileManager.default.removeItem(at: invalid)
        }
        try FileManager.default.copyItem(at: audio, to: newer)
        try Data("無効な音源".utf8).write(to: invalid)
        func waitForImport() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while share.importingAudio, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard !share.importingAudio else { throw CocoaError(.fileReadUnknown) }
        }

        share.importAudio(audio)
        share.importAudio(newer)
        try await waitForImport()
        guard let kept = share.audioURL, share.audioName == newer.lastPathComponent, share.error == nil else {
            throw PhotoVideoExporter.Failure.message("新しい音源への切り替えを確認できませんでした。")
        }
        share.importAudio(invalid)
        try await waitForImport()
        let staged = try FileManager.default.contentsOfDirectory(atPath: kept.deletingLastPathComponent().path)
        guard share.error != nil, share.audioURL == kept, staged == [kept.lastPathComponent] else {
            throw PhotoVideoExporter.Failure.message("失敗した音源の後片付けを確認できませんでした。")
        }
        share.removeAudio()
        guard share.audioURL == nil, !FileManager.default.fileExists(atPath: kept.path) else {
            throw PhotoVideoExporter.Failure.message("音源を削除できませんでした。")
        }
        share.importAudio(newer)
        share.stop()
        share.importAudio(audio)
        let directory = kept.deletingLastPathComponent()
        let deadline = ContinuousClock.now + .seconds(5)
        while FileManager.default.fileExists(atPath: directory.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !share.importingAudio, share.audioURL == nil, !FileManager.default.fileExists(atPath: directory.path) else {
            throw PhotoVideoExporter.Failure.message("共有画面を閉じたあとの音源が残っています。")
        }
    }
}
#endif
