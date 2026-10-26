#if DEBUG
import SoundWalkCore
import SwiftUI

struct ResearchMusicView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ResearchMusicSettings.lyricsKey) private var lyricsEnabled = false
    @AppStorage(ResearchMusicSettings.motionKey) private var motionEnabled = false
    @AppStorage("researchAppleStorefront") private var storefront = "jp"
    @State private var client = ResearchMusicClient.shared
    @State private var bearer = ""
    @State private var userToken = ""
    @State private var credentialStatus: String?
    @State private var songID: String = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--music-research-song"), index + 1 < args.count else { return "" }
        return args[index + 1]
    }()
    @State private var probe: Probe?
    @State private var loading = false
    @State private var lines: [LyricLine]?
    @State private var video: URL?
    @State private var parseStatus: String?

    private struct Probe: Hashable {
        let id = UUID()
        let songID: String
        let revision: Int
    }

    var body: some View {
        List {
            Section {
                Toggle("研究用の歌詞取得", isOn: $lyricsEnabled)
                    .accessibilityIdentifier("research.lyrics")
                Toggle("プレイヤーの動画アートワーク", isOn: $motionEnabled)
                    .accessibilityIdentifier("research.motion")
                NavigationLink("自作の歌詞・動画で表示を試す") {
                    ResearchPlaybackPreview(lines: ResearchFixtures.lines, videoURL: ResearchFixtures.videoURL, sample: true)
                }
                .accessibilityIdentifier("research.sample")
            } footer: {
                Text("Debugビルド専用です。取得できないときは既存の歌詞配信元・静止画を使います。研究用TTMLと動画URLのキャッシュはメモリ内だけです。")
            }

            Section {
                SecureField("歌詞用Bearer（任意）", text: $bearer)
                    .textContentType(.password)
                    .accessibilityIdentifier("research.bearer")
                SecureField("media-user-token（任意）", text: $userToken)
                    .textContentType(.password)
                    .accessibilityIdentifier("research.userToken")
                Button("認証情報をKeychainに保存") {
                    do {
                        try client.saveCredentials(bearer: bearer, userToken: userToken)
                        bearer = ""
                        userToken = ""
                        credentialStatus = "端末内に保存しました"
                        invalidateProbe()
                    } catch { credentialStatus = error.localizedDescription }
                }
                .disabled(bearer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                          userToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("保存した認証情報を削除", role: .destructive) {
                    do {
                        try client.deleteCredentials()
                        credentialStatus = "保存した認証情報を削除しました"
                        bearer = ""
                        userToken = ""
                        invalidateProbe()
                    } catch { credentialStatus = error.localizedDescription }
                }
                Text("認証：\(client.authenticationSummary)")
                    .font(.caption).foregroundStyle(.secondary)
                if let credentialStatus { Text(credentialStatus).font(.caption) }
            } header: {
                Text("研究用の認証")
            } footer: {
                Text("動画はApple Webの公開クライアント認証を自動取得します。歌詞は未入力ならMusicKitで試し、media-user-tokenだけを保存した場合はWeb経路を使います。自分のアカウントで利用権のある認証情報だけを入力してください。入力値はこの端末のKeychainに保存し、Appleへの通信だけに使います。値を画面やログへ再表示しません。")
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .privacySensitive()

            Section {
                TextField("Apple Musicの曲ID（数字）", text: $songID)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("research.songID")
                Button("再生中の曲IDを使う") {
                    songID = model.coordinator.nowPlaying?.track.id ?? ""
                }
                .disabled(model.coordinator.nowPlaying == nil)
                TextField("地域（例：jp）", text: $storefront)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("この曲の取得を試す") {
                    lines = nil
                    video = nil
                    parseStatus = nil
                    probe = Probe(songID: songID, revision: client.revision)
                }
                .disabled(loading || (!lyricsEnabled && !motionEnabled) ||
                          AppleMusicResearchPayload.url(storefront: storefront, kind: "songs", id: songID) == nil)
                .accessibilityIdentifier("research.probe")
                if loading { ProgressView("取得しています…") }
                Text("歌詞：\(client.lyricsStatus)").font(.caption)
                Text("動画：\(client.motionStatus)").font(.caption)
                Text("認証：\(client.authenticationSummary)").font(.caption).foregroundStyle(.secondary)
                if !client.lyricsDiagnostics.isEmpty || !client.motionDiagnostics.isEmpty {
                    DisclosureGroup("通信診断（認証情報・歌詞本文は含みません）") {
                        if !client.lyricsDiagnostics.isEmpty {
                            Text("歌詞\n" + client.lyricsDiagnostics.joined(separator: "\n"))
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if !client.motionDiagnostics.isEmpty {
                            Text("動画\n" + client.motionDiagnostics.joined(separator: "\n"))
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    .accessibilityIdentifier("research.diagnostics")
                }
                if let parseStatus { Text(parseStatus).font(.caption) }
                if lines != nil || video != nil {
                    NavigationLink("取得した内容を表示") {
                        ResearchPlaybackPreview(lines: lines ?? [], videoURL: video, sample: false)
                    }
                }
                Button("認証拒否・キャッシュをリセット") {
                    client.reset()
                    invalidateProbe()
                }
            } header: {
                Text("曲を指定して検証")
            } footer: {
                Text("MusicKitが使える場合はアカウントの地域、Web認証だけの場合は入力した地域を使います。401・403はリセットまで停止し、429・通信障害では1分待ちます。空の歌詞応答や動画項目の省略だけでは、作品にデータがないと断定できません。通信診断で認証経路・HTTP状態・アルバムIDを確認できます。")
            }
        }
        .navigationTitle("Apple Music研究")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: lyricsEnabled) { client.reset(); invalidateProbe() }
        .onChange(of: motionEnabled) { client.reset(); invalidateProbe() }
        .onChange(of: storefront) { client.reset(); invalidateProbe() }
        .onChange(of: songID) { invalidateProbe() }
        .onDisappear { bearer = ""; userToken = "" }
        .task(id: probe) {
            guard let probe else { return }
            loading = true
            defer { if self.probe == probe { loading = false } }
            async let ttml = client.lyrics(trackID: probe.songID)
            async let movie = client.motionArtwork(trackID: probe.songID)
            let (text, url) = await (ttml, movie)
            guard !Task.isCancelled, self.probe == probe, probe.revision == client.revision else { return }
            lines = text.flatMap(LyricsService.parseTTML)
            video = url
            if let lines {
                let timed = lines.filter { !$0.words.isEmpty }.count
                parseStatus = "解析：\(lines.filter { !$0.isInterlude }.count)行／単語・音節時刻付き \(timed)行"
            } else if text != nil { parseStatus = "TTMLは取得できましたが、時刻付きの行がありません" }
        }
    }

    private func invalidateProbe() {
        probe = nil
        loading = false
        lines = nil
        video = nil
        parseStatus = nil
    }
}

/// Apple Musicの音声とは独立した確認用時計。再生・停止・シークで同じ歌詞描画を試す。
private struct ResearchPlaybackPreview: View {
    let lines: [LyricLine]
    let videoURL: URL?
    let sample: Bool
    @State private var playing = true
    @State private var anchor = Date()
    @State private var offset: Double = 0
    @State private var ready = false
    @State private var showsVideo = true
    private var duration: Double { max(Double(lines.last?.endMs ?? 16000) / 1000, 16) }

    private var position: Double {
        let seconds = offset + (playing ? Date().timeIntervalSince(anchor) : 0)
        return seconds.truncatingRemainder(dividingBy: duration)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width - 40, 260)
            VStack(spacing: 16) {
                MotionArtwork(artworkURL: nil, videoURL: showsVideo ? videoURL : nil, side: side,
                              cornerRadius: 20, isPlaying: playing) { ready = $0 }
                    .overlay(alignment: .bottom) {
                        if !lines.isEmpty {
                            LyricsLine(lines: lines, isPlaying: playing, positionMs: { Int(position * 1000) })
                                .padding(14)
                        }
                    }
                Text(ready ? (playing ? "動画を再生中（無音）" : "動画を一時停止中") : "静止画を表示中")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("research.videoStatus")
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    Slider(value: Binding(get: { position }, set: { offset = $0; anchor = .now }), in: 0...duration)
                        .accessibilityLabel("検証用の再生位置")
                }
                HStack(spacing: 28) {
                    Button("先頭へ") { offset = 0; anchor = .now }
                    Button(playing ? "一時停止" : "再生") {
                        offset = position
                        anchor = .now
                        playing.toggle()
                    }
                    .accessibilityIdentifier("research.playPause")
                    Toggle("動画", isOn: $showsVideo).fixedSize()
                        .accessibilityIdentifier("research.showVideo")
                }
                if !lines.isEmpty {
                    LyricsFullView(lines: lines, isPlaying: playing, positionMs: { Int(position * 1000) }, onSeek: {
                        offset = Double($0) / 1000
                        anchor = .now
                    })
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(20)
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(sample ? "自作素材で表示確認" : "取得結果の表示確認")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }
}

private enum ResearchFixtures {
    static var videoURL: URL? { Bundle.main.url(forResource: "ResearchMotion", withExtension: "mp4") }
    static let lines = LyricsService.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
    <p begin="0s" end="5s"><span begin="0s" end="1s">光</span><span begin="1s" end="2.5s">の中を </span><span begin="2.5s" end="5s">歩こう</span></p>
    <p begin="5s" end="10s"><span begin="5s" end="7s">Hello </span><span begin="7s" end="10s">morning</span><span ttm:role="x-bg"><span begin="8s" end="10s">(hello)</span></span></p>
    <p begin="10s" end="13s">ここは行ごとの同期</p>
    <p begin="13s" end="16s"><span begin="13s" end="14.5s">もう一度 </span><span begin="14.5s" end="16s">歩こう</span></p>
    </div></body></tt>
    """) ?? []
}
#endif
