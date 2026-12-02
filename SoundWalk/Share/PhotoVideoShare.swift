import AVKit
import Observation
import SoundWalkCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class PhotoVideoShare {
    let preview = PhotoVideoPreview()
    var startSeconds: Double = 0
    var durationSeconds: Double = 15
    var audioOriginSeconds: Double = 0
    var usesMotion = true
    var showsLyrics = true
    private(set) var audioURL: URL?
    private(set) var audioName: String?
    private(set) var importingAudio = false
    private(set) var lyricTimeline = LyricPlaybackTimeline(lines: [])
    var lines: [LyricLine] { lyricTimeline.lines }
    private(set) var motionURL: URL?
    private(set) var preparing = false
    private(set) var exporting = false
    private(set) var progress: Double = 0
    private(set) var status = ""
    private(set) var output: URL?
    private(set) var player: AVPlayer?
    var error: String?
    private var prepared = false
    private var task: Task<Void, Never>?
    @ObservationIgnored private var audioImport: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoShare-\(UUID().uuidString)", isDirectory: true)

    struct Configuration: Equatable {
        let start: Double, duration: Double, audioOrigin: Double
        let motion: Bool, lyrics: Bool
        let audio: URL?
    }
    var configuration: Configuration {
        Configuration(start: startSeconds, duration: durationSeconds, audioOrigin: audioOriginSeconds,
                      motion: usesMotion, lyrics: showsLyrics, audio: audioURL)
    }
    func clip(for item: PhotoShareItem) -> ShareVideoTiming.Clip {
        let start = startSeconds.isFinite ? min(max(startSeconds, 0), 86_400) : 0
        let duration = durationSeconds.isFinite ? min(max(durationSeconds, 1), 30) : 15
        return ShareVideoTiming.Clip(startMs: Int((start * 1000).rounded()), durationMs: Int(duration * 1000),
                                     songDurationMs: item.songDurationMs)
    }
    func togglePreview(item: PhotoShareItem) {
        if preview.isRunning {
            preview.stop()
        } else {
            player?.pause()
            guard !exporting, !importingAudio, audioOriginSeconds.isFinite, (0...86_400).contains(audioOriginSeconds) else { return }
            preview.start(item: item, clip: clip(for: item), audioURL: audioURL,
                          audioOriginMs: Int((audioOriginSeconds * 1000).rounded()))
        }
    }
    var motionDescription: String {
        preparing ? "アートワークを確認中" : motionURL == nil ? "静止画を使用" : "アニメーションあり"
    }
    var lyricsDescription: String {
        if preparing { return "歌詞を確認中" }
        if lines.isEmpty { return "同期歌詞を取得できませんでした" }
        return lines.contains(where: \.hasWordTiming) ? "単語・音節の時刻付き" : "行の時刻付き（塗り進めなし）"
    }

    func prepare(_ item: PhotoShareItem) async {
        guard !prepared, !preparing else { return }
        preparing = true
        startSeconds = Double(item.songPositionMs ?? 0) / 1000
        defer { preparing = false }
        guard let song = item.song, let id = song.trackID else { prepared = true; return }
        let track = TrackInfo(id: id, title: song.title, artist: song.subtitle ?? "", album: song.detail,
                              durationMs: item.songDurationMs ?? 0, artworkURL: song.artworkURL)
        async let lyrics = LyricsService.shared.lyrics(for: track)
        let motion = await AppleMusicWebClient.shared.motionArtwork(trackID: id)
        let result = await lyrics
        guard !Task.isCancelled else { return }
        lyricTimeline = LyricPlaybackTimeline(lines: result ?? [])
        motionURL = motion
        prepared = true
    }

    func invalidate() {
        preview.stop(resetPosition: true)
        player?.pause()
        player = nil
        if let output { try? FileManager.default.removeItem(at: output) }
        output = nil
        error = nil
    }
    func cancel() { task?.cancel() }
    func stop() {
        guard !stopped else { return }
        stopped = true
        preview.stop()
        task?.cancel()
        let pendingAudio = audioImport
        cancelAudioImport()
        player?.pause()
        player = nil
        // 書き出し終了を待ってから、この共有画面の一時ファイルだけを削除する。
        let running = task
        let directory = folder
        let audition = preview
        Task {
            await audition.finish()
            await running?.value
            await pendingAudio?.value
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func importAudio(_ url: URL) {
        guard !stopped, !exporting else { return }
        audioImport?.cancel()
        importingAudio = true
        error = nil
        preview.stop()
        let copy = folder.appendingPathComponent("audio-\(UUID().uuidString)").appendingPathExtension(url.pathExtension)
        audioImport = Task {
            var installed = false
            defer {
                if !installed { try? FileManager.default.removeItem(at: copy) }
                if !Task.isCancelled {
                    audioImport = nil
                    importingAudio = false
                }
            }
            do {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let worker = Task.detached(priority: .userInitiated) { try await Self.copyAudio(url, to: copy) }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                let previous = audioURL
                invalidate()
                audioURL = copy
                audioName = url.lastPathComponent
                installed = true
                removeImportedAudio(previous)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? PhotoVideoExporter.Failure)?.localizedDescription ?? "音源ファイルを読み込めませんでした。"
            }
        }
    }

    private nonisolated static func copyAudio(_ url: URL, to copy: URL) async throws {
        try Task.checkCancellation()
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: url, to: copy)
        try Task.checkCancellation()
        let asset = AVURLAsset(url: copy)
        guard try await !asset.load(.hasProtectedContent), try await asset.load(.isExportable),
              try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw PhotoVideoExporter.Failure.message("この音源は動画に合成できません。保護されていない音源を選んでください。")
        }
    }

    private func cancelAudioImport() {
        audioImport?.cancel()
        audioImport = nil
        importingAudio = false
    }

    private func removeImportedAudio(_ file: URL?) {
        guard let file, file.deletingLastPathComponent().path == folder.path else { return }
        try? FileManager.default.removeItem(at: file)
    }

    func removeAudio() {
        cancelAudioImport()
        invalidate()
        removeImportedAudio(audioURL)
        audioURL = nil
        audioName = nil
    }
    func export(item: PhotoShareItem, photo: UIImage, artwork: UIImage?, tint: Color, format: ShareCardFormat) {
        guard !stopped, !exporting, !importingAudio else { return }
        guard startSeconds.isFinite, (0...86_400).contains(startSeconds),
              durationSeconds.isFinite, (1...30).contains(durationSeconds),
              audioOriginSeconds.isFinite, (0...86_400).contains(audioOriginSeconds) else {
            error = "開始位置・動画の長さ・音源の先頭位置を確認してください。"
            return
        }
        invalidate()
        exporting = true
        progress = 0
        status = "書き出しを準備中"
        let request = PhotoVideoExporter.Request(item: item, photo: photo, artwork: artwork, tint: tint, format: format,
                    clip: ShareVideoTiming.Clip(startMs: Int((startSeconds * 1000).rounded()), durationMs: Int(durationSeconds * 1000), songDurationMs: item.songDurationMs),
                    lyrics: showsLyrics ? lyricTimeline : nil, motionURL: usesMotion ? motionURL : nil,
                    audioURL: audioURL, audioOriginMs: Int((audioOriginSeconds * 1000).rounded()))
        task = Task {
            defer { exporting = false; task = nil }
            do {
                var lastProgressUpdate = ContinuousClock.now
                let url = try await PhotoVideoExporter.export(request, folder: folder) { progress, status in
                    // 状態が変わったらすぐ表示し、同じ工程の進捗だけを間引く。
                    let now = ContinuousClock.now
                    guard status != self.status || lastProgressUpdate.duration(to: now) >= .milliseconds(125) else { return }
                    lastProgressUpdate = now
                    self.progress = progress
                    if self.status != status { self.status = status }
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: url)
                    throw CancellationError()
                }
                output = url
                let preview = AVPlayer(url: url)
                preview.allowsExternalPlayback = false
                preview.preventsDisplaySleepDuringVideoPlayback = false
                player = preview // ユーザーが再生を押すまでは音を鳴らさない。
            } catch is CancellationError {
                status = "書き出しを中止しました"
            } catch {
                self.error = (error as? PhotoVideoExporter.Failure)?.localizedDescription ?? "動画を書き出せませんでした。通信や空き容量を確認して再試行してください。"
            }
        }
    }

    #if DEBUG
    func useDemo(lines: [LyricLine], motion: URL?, audio: URL?) {
        lyricTimeline = LyricPlaybackTimeline(lines: lines)
        motionURL = motion
        audioURL = audio
        audioName = audio == nil ? nil : "確認用の音源.wav"
        prepared = true
        startSeconds = 2
        durationSeconds = 6
    }
    #endif
}

struct PhotoVideoOptions: View {
    @Bindable var video: PhotoVideoShare
    let item: PhotoShareItem
    @Binding var format: ShareCardFormat
    @State private var choosingAudio = false
    @State private var showsDetails = false
    private var maximumStart: Double { max(Double(item.songDurationMs ?? 600_000) / 1000 - 0.1, 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("開始位置").font(.subheadline.weight(.semibold))
                    Text(Self.time(video.startSeconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Menu {
                        Picker("レイアウト", selection: $format) {
                            Text("縦長 9:16").tag(ShareCardFormat.story)
                            Text("正方形 1:1").tag(ShareCardFormat.square)
                        }
                    } label: {
                        Label(format == .story ? "縦長" : "正方形", systemImage: format == .story ? "rectangle.portrait" : "square")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("レイアウト、\(format == .story ? "縦長" : "正方形")")
                    .accessibilityIdentifier("photo.video.format")
                }
                if item.song != nil {
                    Slider(value: $video.startSeconds, in: 0...max(1, maximumStart), step: 0.1)
                        .accessibilityLabel("動画の曲内開始位置")
                        .accessibilityIdentifier("photo.video.start")
                }
                Picker("動画の長さ", selection: $video.durationSeconds) {
                    Text("5秒").tag(5.0); Text("10秒").tag(10.0); Text("15秒").tag(15.0); Text("30秒").tag(30.0)
                    #if DEBUG
                    if video.durationSeconds == 6 { Text("6秒").tag(6.0) }
                    #endif
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("photo.video.duration")
                if let duration = item.songDurationMs, video.startSeconds + video.durationSeconds > Double(duration) / 1000 {
                    Text("曲の終わりまでの長さになります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if item.song != nil {
                HStack(spacing: 10) {
                    Toggle(isOn: $video.showsLyrics) { Label("歌詞", systemImage: "text.alignleft").frame(maxWidth: .infinity, minHeight: 32) }
                        .disabled(video.lines.isEmpty)
                        .accessibilityHint(video.lyricsDescription)
                        .accessibilityIdentifier("photo.video.lyrics")
                    Toggle(isOn: $video.usesMotion) { Label("動くジャケット", systemImage: "livephoto").frame(maxWidth: .infinity, minHeight: 32) }
                        .disabled(video.motionURL == nil)
                        .accessibilityHint(video.motionDescription)
                        .accessibilityIdentifier("photo.video.motion")
                }
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .font(.subheadline.weight(.medium))
            }
            DisclosureGroup(isExpanded: $showsDetails) {
                audioOptions.padding(.top, 12)
            } label: {
                HStack(spacing: 8) {
                    Label("音声と詳細設定", systemImage: "waveform")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text(video.audioURL == nil ? "音声なし" : "音声付き")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("photo.video.details")
        }
        .disabled(video.exporting || video.preparing)
        .fileImporter(isPresented: $choosingAudio, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { video.importAudio(url) }
        }
    }

    private var audioOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apple Musicは試聴用です。動画に音声を入れるには、音源ファイルを追加してください。")
                .font(.caption).foregroundStyle(.secondary)
            if video.importingAudio {
                ProgressView("音源を読み込み中")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let name = video.audioName {
                HStack {
                    Label(name, systemImage: "music.note").font(.subheadline).lineLimit(1)
                    Spacer()
                    Button("削除", role: .destructive) { video.removeAudio() }
                        .font(.subheadline).frame(minHeight: 44)
                }
                HStack {
                    Text("音源の先頭位置").font(.subheadline)
                    Spacer()
                    TextField("秒", value: $video.audioOriginSeconds, format: .number.precision(.fractionLength(1)))
                        .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 70, height: 44)
                        .accessibilityLabel("音源の先頭の曲内位置、秒")
                    Text("秒").font(.subheadline)
                }
                Text("曲全体の音源は0秒。途中からの音源は、先頭が曲の何秒目かを指定します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button { choosingAudio = true } label: {
                Label(video.audioURL == nil ? "音源ファイルを追加" : "音源ファイルを変更", systemImage: "plus.circle")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
            if let position = item.songPositionMs {
                Button { video.startSeconds = Double(position) / 1000 } label: {
                    Label("撮影した位置に戻す（\(Self.time(Double(position) / 1000))）", systemImage: "arrow.uturn.backward")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
        }
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00.0" }
        let value = max(0, min(seconds, 86400))
        return String(format: "%d:%04.1f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }
}

struct PhotoVideoActions: View {
    let video: PhotoVideoShare
    let item: PhotoShareItem
    let photo: UIImage?
    let artwork: UIImage?
    let tint: Color
    let format: ShareCardFormat

    var body: some View {
        ShareEditorFooter {
            if video.exporting {
                HStack {
                    Text(video.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("キャンセル") { video.cancel() }.font(.subheadline).frame(minHeight: 44)
                }
                ProgressView(value: video.progress).accessibilityLabel("動画の作成状況")
            } else {
                if let url = video.output {
                    Button { video.player?.pause(); ActivityShare.present(video: url, title: item.shareTitle, url: item.song?.url) } label: {
                        SharePrimaryLabel(title: "動画を共有")
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .accessibilityIdentifier("photo.video.send")
                } else {
                    Button {
                        guard let photo else { return }
                        video.export(item: item, photo: photo, artwork: artwork, tint: tint, format: format)
                    } label: { SharePrimaryLabel(title: "動画を作成", symbol: "video.badge.plus") }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .disabled(photo == nil || video.preparing || !video.startSeconds.isFinite || !video.audioOriginSeconds.isFinite || video.audioOriginSeconds < 0)
                    .accessibilityIdentifier("photo.video.create")
                }
                Label(video.audioURL == nil ? "音声なしの動画" : "音声付きの動画", systemImage: video.audioURL == nil ? "speaker.slash" : "speaker.wave.2")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct PhotoVideoInstagramHelp: View {
    let song: MusicShareItem
    let start: Double
    @State private var copied = false

    var body: some View {
        DisclosureGroup("Instagramで音楽を付ける") {
            VStack(alignment: .leading, spacing: 10) {
                Text([song.title, song.subtitle].compactMap { $0 }.joined(separator: " — "))
                    .font(.subheadline).textSelection(.enabled)
                Text("Instagramで曲を選び、開始位置を\(PhotoVideoOptions.time(start))に合わせてください。")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    UIPasteboard.general.string = [song.title, song.subtitle].compactMap { $0 }.joined(separator: " ")
                    copied = true
                } label: {
                    Label(copied ? "コピーしました" : "曲名とアーティストをコピー", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
            .padding(.top, 12)
        }
        .font(.subheadline)
    }
}
