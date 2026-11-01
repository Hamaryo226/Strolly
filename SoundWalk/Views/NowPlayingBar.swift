import SoundWalkCore
import SwiftUI

/// 地図の下に浮かべる再生中のバー。
/// 詳細シートが出ている間は、ジャケットだけの角丸四角に縮んで右に寄り、シートの上に乗る。
/// ジャケットの大きさと形は変えず、まわりのガラスだけが縮む（角の丸みはジャケットと同心になる）。
/// 縮み具合（`compactness`、0=バー、1=丸）はシートの上端の位置から毎フレーム決まるので、
/// シートを開く・閉じる・指で引き下げる動きに合わせて、大きさと位置がなめらかに変わる
struct NowPlayingBar: View {
    let nowPlaying: NowPlaying?
    /// 0...1。0で横長のバー、1でジャケットだけの角丸四角
    let compactness: CGFloat
    var onTap: () -> Void = {}

    @State private var availableWidth: CGFloat = 0

    /// ジャケットは常にこの大きさ（縮めても変形させない）
    private static let artworkSize: CGFloat = 40
    /// 縮んだときのジャケットのまわりの余白
    private static let compactInset: CGFloat = 8
    private static let compactSize: CGFloat = artworkSize + compactInset * 2
    private static let fullHeight: CGFloat = 60
    /// 縮んだときの角の丸み。ジャケットの角丸と同心にする
    private static let compactRadius: CGFloat = ArtworkStyle.cornerRadius + compactInset

    private var t: CGFloat { min(max(compactness, 0), 1) }

    private func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }

    /// 文字は丸に近づくと早めに消し、バーに戻るときは広がりきる手前から出す
    private var textOpacity: CGFloat { max(0, 1 - t * 2.2) }

    var body: some View {
        let width = availableWidth > 0 ? lerp(availableWidth, Self.compactSize) : nil
        let height = lerp(Self.fullHeight, Self.compactSize)
        let radius = lerp(22, Self.compactRadius)

        // 使える幅は、中身に左右されない枠（高さだけ決めた透明な枠）で測る。
        // バー自身の幅で測ると、横向きで測った広い幅のまま縦に戻っても縮まらない（自分の幅が枠を押し広げる）
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .overlay(alignment: .trailing) {
                content
                    .frame(width: width, height: height, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .modifier(BarGlass(cornerRadius: radius))
                    .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .onTapGesture(perform: onTap)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("プレイヤーを開く")
            }
            // 曲が変わるときはキビキビ入れ替える（縮み具合はシートに合わせて毎フレーム変わるので付けない）
            .animation(.snappy(duration: 0.3), value: nowPlaying?.track.id)
            .animation(.snappy(duration: 0.3), value: nowPlaying?.isPlaying)
            .accessibilityElement(children: t > 0.5 ? .ignore : .contain)
            .accessibilityLabel(t > 0.5 ? (nowPlaying.map { "再生中: \($0.track.title)" } ?? "再生を待っています") : "")
    }

    private var content: some View {
        HStack(spacing: 10) {
            if let now = nowPlaying {
                Artwork(url: now.track.artworkURL, size: Self.artworkSize)
                    .id(now.track.id)
                    .transition(.blurReplace)
                VStack(alignment: .leading, spacing: 1) {
                    Text(now.track.title)
                        .font(.subheadline.weight(.semibold))
                    Text(now.track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .id(now.track.id)
                .transition(.blurReplace)
                .opacity(textOpacity)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text(now.isPlaying ? "再生中" : "一時停止中")
                        .contentTransition(.opacity)
                    AppleMusicMark(style: .inline)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
                .opacity(textOpacity)
            } else if let radio = LiveRadioState.shared.info {
                // ライブラジオ（曲ではないので記録しない。名前と一時停止だけ）
                Artwork(url: radio.artworkURL, size: Self.artworkSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(radio.title)
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 4) {
                        Text("ライブ")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(.red, in: RoundedRectangle(cornerRadius: 3))
                        if let subtitle = radio.subtitle { Text(subtitle) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .opacity(textOpacity)
                Spacer(minLength: 8)
                Button {
                    LiveRadioState.shared.togglePlayback()
                } label: {
                    Image(systemName: LiveRadioState.shared.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LiveRadioState.shared.isPlaying ? "一時停止" : "再生")
                .opacity(textOpacity)
            } else {
                Image(systemName: "music.note")
                    .font(.title3)
                    .frame(width: lerp(20, Self.artworkSize))
                Text("再生を待っています…")
                    .font(.subheadline)
                    .opacity(textOpacity)
                Spacer(minLength: 0)
            }
        }
        // 縮んだときはジャケットが真ん中に来るよう、左の余白も縮める（56 = 8 + 40 + 8）
        .padding(.leading, lerp(14, Self.compactInset))
        .padding(.trailing, 14)
        .frame(width: max(availableWidth, Self.compactSize), alignment: .leading)
    }
}

/// Liquid Glass（iOS 26+）。それより前は素材で代用
private struct BarGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.glassCard(cornerRadius: cornerRadius)
        }
    }
}

/// 地図に浮かべる、今歌っている1行の歌詞（再生中のバーの右上）。プレイヤーと同じく暗いガラスに載せる。
/// 時刻付きの歌詞がある曲を再生している間だけ出す（設定の「地図にも歌詞を表示」でオフにできる）。タップするとプレイヤーを開く
struct MapLyricsPill: View {
    /// 横幅の上限。指定がなければ画面の widthFraction まで
    var maxWidth: CGFloat?
    /// 画面の幅に対する横幅の上限
    var widthFraction: CGFloat = 0.62
    var onTap: () -> Void = {}

    @Environment(AppModel.self) private var model
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @AppStorage(LyricsSettings.onMapKey) private var showsOnMap = true
    @AppStorage(AppleMusicWebSettings.lyricsKey) private var retrievesLyrics = true
    @AppStorage(AppleMusicWebSettings.revisionKey) private var lyricsRevision = 0
    @State private var lyrics: [LyricLine]?
    @State private var lyricsTrackID: String?
    /// 前奏・間奏の間か。地図では「…」を出さず、ガラスごと引っ込める（地図の上に中身のない飾りを残さない）
    @State private var isInterlude = true

    private var coordinator: RecordingCoordinator { model.coordinator }

    var body: some View {
        let now = coordinator.nowPlaying
        // 曲が変わったら、新しい曲の歌詞が来るまで前の曲の歌詞は出さない
        let visible = showsLyrics && showsOnMap && retrievesLyrics && now?.isPlaying == true && lyricsTrackID == now?.track.id && !isInterlude
        ZStack {
            if visible, let now, let lyrics {
                LyricsLine(lines: lyrics, isPlaying: now.isPlaying,
                           positionMs: { positionMs(duration: max(now.track.durationMs, 1)) },
                           font: .system(.subheadline, design: .default).weight(.bold),
                           backgroundFont: .system(.caption, design: .default).weight(.bold), lineLimit: nil,
                           // 後ろで重ねて歌う声は、本文のガラスの下に別の小さなガラスで出す
                           chrome: LyricChrome(horizontal: 14, vertical: 7, cornerRadius: 16))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onTap)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("プレイヤーを開く")
                    .id(now.track.id)
                    .transition(.blurReplace)
            }
        }
        // 長い行は「…」で切らずに、全部折り返して出す（地図を広く覆わないよう、幅は画面の6割ほどまで）
        .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in min(width * widthFraction, maxWidth ?? .infinity) }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.spring(duration: 0.45, bounce: 0), value: visible)
        .animation(.spring(duration: 0.45, bounce: 0), value: now?.track.id)
        .task(id: "\(showsLyrics && showsOnMap && retrievesLyrics ? now?.track.id ?? "" : ""):lyrics:\(lyricsRevision)") { await load() }
        // 前奏・間奏に入ったか・抜けたかを見張る（行の切り替えと同じ決め方）
        .task(id: lyricsTrackID) {
            var current: LyricLine?
            while !Task.isCancelled {
                if let lyrics, let now = coordinator.nowPlaying {
                    let heard = positionMs(duration: max(now.track.durationMs, 1)) - LyricsLine.outputLatencyMs
                    current = LyricSweep.currentLine(in: lyrics, heardMs: heard, previous: current)
                    let interlude = current?.isInterlude ?? true
                    if interlude != isInterlude { isInterlude = interlude }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func load() async {
        guard showsLyrics, showsOnMap, retrievesLyrics, let track = coordinator.nowPlaying?.track else {
            lyrics = nil
            lyricsTrackID = nil
            return
        }
        lyrics = nil
        lyricsTrackID = nil
        isInterlude = true
        #if DEBUG
        if model.isDemoPlayback {
            lyrics = DemoLyrics.lines
            lyricsTrackID = track.id
            return
        }
        #endif
        // プレイヤーと同じ所から探す（一度調べた曲は覚えているので、プレイヤーを開いても探し直さない）
        // 通信できなかったときは、少し待って探し直す（曲が変わればやめる）
        let found = await LyricsService.shared.lyricsRetrying(for: track)
        guard !Task.isCancelled, track.id == coordinator.nowPlaying?.track.id else { return }
        lyrics = found
        lyricsTrackID = track.id
        // 次の曲の歌詞も先に探しておく
        await LyricsPrefetch.upcoming(after: track, model: model)
    }

    /// 前回取れた位置から時計で進めた、今の曲内位置
    private func positionMs(duration: Int) -> Int {
        // Apple Music は、プレイヤーから直に読む
        if let id = coordinator.nowPlaying?.track.id, MusicLinks.isCatalogID(id),
           let live = AppleMusicCatalog.shared.livePositionMs(trackID: id) {
            return min(max(live, 0), duration)
        }
        guard let snapshot = coordinator.lastSnapshot, snapshot.track?.id == coordinator.nowPlaying?.track.id else { return 0 }
        var ms = snapshot.progressMs
        if snapshot.isPlaying { ms += Int(Date().timeIntervalSince(snapshot.observedAt) * 1000) }
        return min(max(ms, 0), duration)
    }
}
