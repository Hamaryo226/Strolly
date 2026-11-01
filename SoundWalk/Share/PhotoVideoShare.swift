import AVKit
import Observation
import SoundWalkCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class PhotoVideoShare {
    var startSeconds: Double = 0
    var durationSeconds: Double = 15
    var audioOriginSeconds: Double = 0
    var usesMotion = true
    var showsLyrics = true
    var audioURL: URL?
    var audioName: String?
    private(set) var lines: [LyricLine] = []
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
        lines = result ?? []
        motionURL = motion
        prepared = true
    }

    func invalidate() {
        player?.pause()
        player = nil
        if let output { try? FileManager.default.removeItem(at: output) }
        output = nil
        error = nil
    }
    func cancel() { task?.cancel() }
    func stop() {
        task?.cancel()
        player?.pause()
        player = nil
        // 書き出し終了を待ってから、この共有画面の一時ファイルだけを削除する。
        let running = task
        let directory = folder
        Task { await running?.value; try? FileManager.default.removeItem(at: directory) }
    }
    func importAudio(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent("audio-\(UUID().uuidString)").appendingPathExtension(url.pathExtension)
            try FileManager.default.copyItem(at: url, to: copy)
            let asset = AVURLAsset(url: copy)
            guard try await !asset.load(.hasProtectedContent), try await asset.load(.isExportable),
                  try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
                try? FileManager.default.removeItem(at: copy)
                throw PhotoVideoExporter.Failure.message("この音源は動画に合成できません。保護されていない音源を選んでください。")
            }
            if let old = audioURL { try? FileManager.default.removeItem(at: old) }
            audioURL = copy
            audioName = url.lastPathComponent
            invalidate()
        } catch {
            self.error = (error as? PhotoVideoExporter.Failure)?.localizedDescription ?? "音源ファイルを読み込めませんでした。"
        }
    }
    func removeAudio() {
        if let audioURL { try? FileManager.default.removeItem(at: audioURL) }
        audioURL = nil
        audioName = nil
        invalidate()
    }
    func export(item: PhotoShareItem, photo: UIImage, artwork: UIImage?, tint: Color, format: ShareCardFormat) {
        guard !exporting else { return }
        guard startSeconds.isFinite, (0...86_400).contains(startSeconds),
              durationSeconds.isFinite, (1...30).contains(durationSeconds),
              audioOriginSeconds.isFinite, (0...86_400).contains(audioOriginSeconds) else {
            error = "開始位置・動画の長さ・音源の先頭位置を確認してください。"
            return
        }
        invalidate()
        exporting = true
        progress = 0
        let request = PhotoVideoExporter.Request(item: item, photo: photo, artwork: artwork, tint: tint, format: format,
                    clip: ShareVideoTiming.Clip(startMs: Int((startSeconds * 1000).rounded()), durationMs: Int(durationSeconds * 1000), songDurationMs: item.songDurationMs),
                    lyrics: showsLyrics ? lines : [], motionURL: usesMotion ? motionURL : nil,
                    audioURL: audioURL, audioOriginMs: Int((audioOriginSeconds * 1000).rounded()))
        task = Task {
            defer { exporting = false; task = nil }
            do {
                let url = try await PhotoVideoExporter.export(request, folder: folder) { progress, status in
                    self.progress = progress; self.status = status
                }
                try Task.checkCancellation()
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
        self.lines = lines; motionURL = motion; audioURL = audio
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
    @State private var choosingAudio = false
    private var maximumStart: Double { max(Double(item.songDurationMs ?? 600_000) / 1000 - 0.1, 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if item.song != nil {
                VStack(alignment: .leading, spacing: 7) {
                    Text("開始位置　\(Self.time(video.startSeconds))").font(.subheadline.monospacedDigit())
                    Slider(value: $video.startSeconds, in: 0...max(1, maximumStart), step: 0.1)
                        .accessibilityLabel("動画の曲内開始位置")
                    if let position = item.songPositionMs {
                        Button("撮影した時点に戻す（\(Self.time(Double(position) / 1000))）") { video.startSeconds = Double(position) / 1000 }
                            .font(.caption)
                    } else {
                        Text("撮影時の再生位置が記録にないため、開始位置を選んでください。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("動画の長さ", selection: $video.durationSeconds) {
                Text("5秒").tag(5.0); Text("10秒").tag(10.0); Text("15秒").tag(15.0); Text("30秒").tag(30.0)
                #if DEBUG
                if video.durationSeconds == 6 { Text("6秒").tag(6.0) }
                #endif
            }
            .pickerStyle(.segmented)
            if let duration = item.songDurationMs, video.startSeconds + video.durationSeconds > Double(duration) / 1000 {
                Text("曲の終わりまでの長さで書き出します。") .font(.caption).foregroundStyle(.secondary)
            }
            if item.song != nil {
                Toggle(isOn: $video.usesMotion) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("アニメーションアートワーク")
                        Text(video.motionDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(video.motionURL == nil)
                Toggle(isOn: $video.showsLyrics) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("歌詞を1行表示")
                        Text(video.lyricsDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(video.lines.isEmpty)
            }
            Divider()
            if let name = video.audioName {
                HStack {
                    Label(name, systemImage: "waveform").lineLimit(1)
                    Spacer()
                    Button("削除") { video.removeAudio() }.font(.caption)
                }
                HStack {
                    Text("音源の先頭の曲内位置").font(.subheadline)
                    Spacer()
                    TextField("秒", value: $video.audioOriginSeconds, format: .number.precision(.fractionLength(1)))
                        .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 70)
                    Text("秒").font(.subheadline)
                }
                Text("曲の全体を含む音源なら0秒。途中からの音源は、その先頭が曲の何秒目かを指定します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button { choosingAudio = true } label: { Label(video.audioURL == nil ? "音源ファイルを追加" : "音源ファイルを変更", systemImage: "plus.circle") }
            Text(video.audioURL == nil ? "音源なしでは無音のMP4になります。Apple Musicの再生音声は取り込めません。" : "選んだ音源を、歌詞と同じ曲内位置から合成します。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 20)
        .disabled(video.exporting || video.preparing)
        .fileImporter(isPresented: $choosingAudio, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { Task { await video.importAudio(url) } }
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
        VStack(spacing: 10) {
            if video.exporting {
                ProgressView(value: video.progress) { Text(video.status).font(.caption) }
                Button("書き出しを中止") { video.cancel() }
            } else if let url = video.output {
                Button { video.player?.pause(); ActivityShare.present(video: url, title: item.shareTitle, url: item.song?.url) } label: {
                    Label("動画を共有", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                if let song = item.song {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Instagramストーリーズで音楽を追加")
                            .font(.subheadline.weight(.semibold))
                        Text([song.title, song.subtitle].compactMap { $0 }.joined(separator: " — "))
                            .font(.subheadline)
                            .textSelection(.enabled)
                        Text("曲の開始位置：\(PhotoVideoOptions.time(video.startSeconds))")
                            .font(.caption.monospacedDigit())
                        Button("曲名・アーティストをコピー", systemImage: "doc.on.doc") {
                            // Instagramの音楽検索に貼り付ける。動画の受け渡し用のデータとは別に、押したときだけコピーする
                            UIPasteboard.general.string = [song.title, song.subtitle].compactMap { $0 }.joined(separator: " ")
                        }
                        .font(.subheadline)
                        Text("Instagramでこの曲を検索し、開始位置を合わせてください。音楽は自動では付きません。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Button {
                    guard let photo else { return }
                    video.export(item: item, photo: photo, artwork: artwork, tint: tint, format: format)
                } label: { Label("動画を書き出す", systemImage: "film").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(photo == nil || video.preparing || !video.startSeconds.isFinite || !video.audioOriginSeconds.isFinite || video.audioOriginSeconds < 0)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
