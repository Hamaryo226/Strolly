import MusicKit
import SwiftUI

/// 初回起動のイントロ（4枚）。Music × Cartography: 聴いた曲と歩いた道が結びつくことを、説明ではなく地図で見せる。
/// - 後ろに1枚の地図を置いたまま、ページごとにカメラと1本のルートが続いて動く（`OnboardingMap`）
/// - 見出しは短い英語、説明・許可の案内・操作は日本語
/// - 下の操作（戻る・ページ・次へ）だけを Liquid Glass にする（地図や文章はガラスにしない）
/// - 許可を求めるのは最後の1枚だけ。Apple Music は必須（記録と再生に要る）、位置情報と歩数・動きはあとでもよい
/// 終えたら onboardingCompleted を立てる（設定の「使い方をもう一度見る」で外すと、また出る）
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("onboardingCompleted") private var completed = false
    @State private var scene: OnboardingScene = .intro
    @State private var sceneStart = Date()
    @State private var forward = true
    /// Apple Music のアクセス（MusicKit の状態は変化を知らせないので、確かめた値を持つ）
    @State private var musicStatus = MusicAuthorization.currentStatus
    /// 今のページの文字が占める所（画面の上の端からの位置）。地図はこの間に収める
    @State private var chrome = OnboardingChrome()

    var body: some View {
        GeometryReader { geometry in
            let fullHeight = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            // 最後の1枚の地図の帯の高さ（画面の上の端から）
            let band = geometry.safeAreaInsets.top + geometry.size.height * 0.30
            ZStack(alignment: .top) {
                Color(uiColor: .systemBackground)
                // 最後の1枚では、地図を上の帯に縮め、下に許可の並びを置く
                // 地図は下の文字のすぐ上で終える（地図の下の端の表記を、文字に重ねない）
                // 文字の位置は安全領域の上の端から測っているので、画面の上の端からに直す
                let mapHeight = scene == .start ? band
                    : (chrome.bottomStart > 0 ? chrome.bottomStart + geometry.safeAreaInsets.top - 20 : fullHeight * 0.7)
                let topInset = mapTopInset(safeTop: geometry.safeAreaInsets.top)
                OnboardingMap(scene: scene, sceneStart: sceneStart, topInset: topInset)
                    .frame(height: mapHeight)
                    .overlay { scrim(topInset: topInset, height: mapHeight) }
                    .clipped()

                page(band: band - geometry.safeAreaInsets.top)
                    .id(scene)
                    .transition(pageTransition)
                    .padding(.top, geometry.safeAreaInsets.top)
                    .padding(.bottom, geometry.safeAreaInsets.bottom)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea()
            .coordinateSpace(.named(OnboardingChrome.space))
            .onPreferenceChange(OnboardingChrome.Key.self) { chrome = $0 }
            // 地図の上の何もない所でもはらえるように
            .contentShape(Rectangle())
            .gesture(swipe)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            OnboardingControls(scene: scene, canFinish: musicStatus == .authorized,
                               back: { go(by: -1) }, next: { go(by: 1) }, finish: { completed = true })
        }
        .toolbar(.hidden, for: .navigationBar)
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : .smooth(duration: 0.55), value: scene)
    }

    @ViewBuilder
    private func page(band: CGFloat) -> some View {
        switch scene {
        case .intro: IntroPage()
        case .discover: DiscoverPage(sceneStart: sceneStart)
        case .recording: RecordingPage(sceneStart: sceneStart)
        case .start: GetStartedPage(musicStatus: $musicStatus, mapBand: band)
        }
    }

    /// 地図の上で文字が重なる高さ。ページが測った文字の位置から決める（文字の大きさ・画面の大きさで変わる）
    private func mapTopInset(safeTop: CGFloat) -> CGFloat {
        guard scene != .start else { return safeTop }
        // 2枚目は、曲の始まりの所の上にジャケットを出すので、その分も空ける
        return chrome.topEnd + safeTop + (scene == .discover ? 56 : 12)
    }

    /// 文字を地図の上で読めるようにする面（上の文字の裏だけを背景の色にし、その下の地図はそのまま見せる）
    @ViewBuilder
    private func scrim(topInset: CGFloat, height: CGFloat) -> some View {
        if scene != .start, height > 0 {
            let background = Color(uiColor: .systemBackground)
            let top = min(topInset / height, 0.7)
            LinearGradient(stops: [.init(color: background.opacity(0.94), location: 0),
                                   .init(color: background.opacity(0.88), location: max(top - 0.04, 0)),
                                   .init(color: .clear, location: min(top + 0.06, 1))],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 40 : -40)),
                           removal: .opacity.combined(with: .offset(x: forward ? -40 : 40)))
    }

    /// 横にはらってもページを移る
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.5,
                      abs(value.translation.width) > 60 else { return }
                go(by: value.translation.width < 0 ? 1 : -1)
            }
    }

    private func go(by delta: Int) {
        guard let next = OnboardingScene(rawValue: scene.rawValue + delta) else { return }
        forward = delta > 0
        sceneStart = Date()
        scene = next
    }
}

// MARK: - 文字の決まり

/// イントロの文字。英語の見出しは大きく太く、日本語の説明は本文の大きさで控えめに
enum OnboardingType {
    /// 見出し（英語）の大きさ。文字の大きさの設定に合わせて変える
    static func headline(_ size: CGFloat) -> Font { .system(size: size, weight: .bold) }
}

private struct Headline: View {
    let text: String
    let japanese: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(OnboardingType.headline(size))
                .tracking(-0.6)
                .lineSpacing(-2)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(japanese)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 01 Introduction

/// 1枚目: 地図の上にルートが生まれる様子が主役。左上に小さくブランド、左下に見出し
private struct IntroPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FootnoteLockup(size: 17)
            .padding(.top, 12)
            .onboardingChrome(.top)
            Spacer(minLength: 24)
            Headline(text: "Music leaves\na trail.", japanese: "聴いた曲と、歩いた場所をひとつに。")
                .onboardingChrome(.bottom)
                .padding(.bottom, 20)
        }
        .padding(.horizontal, 28)
    }
}

// MARK: - 02 Discover

/// 2枚目: 曲を聴き始めた所にジャケット、再生位置の印が道の上を進む。下のプレイヤーの進みと地図の印が同じ動きをする
private struct DiscoverPage: View {
    let sceneStart: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Headline(text: "Every song\nhas a place.", japanese: "曲が流れていた場所を、地図で振り返る。")
                .padding(.top, 16)
                .onboardingChrome(.top)
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 0) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
                let frame = OnboardingScene.discover.frame(at: timeline.date.timeIntervalSince(sceneStart),
                                                           reduceMotion: reduceMotion)
                OnboardingMiniPlayer(song: OnboardingWalk.songs[frame.current ?? 0], progress: frame.progress)
            }
            Text("プレイヤーの再生位置と、地図の上の位置が連動します。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                .padding(.horizontal, 4)
            }
            .onboardingChrome(.bottom)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
    }
}

/// 地図の上に浮かぶプレイヤー（見本。押せない）。曲が変わるとジャケットと曲名をそっと切り替える
private struct OnboardingMiniPlayer: View {
    let song: OnboardingWalk.Song
    let progress: Double

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                OnboardingArtwork(song: song, size: 46)
                    .id(song.id)
                    .transition(.opacity)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .id(song.id)
                .transition(.opacity)
                Spacer(minLength: 0)
                Image(systemName: "pause.fill")
                    .font(.title3)
                    .foregroundStyle(.primary)
            }
            VStack(spacing: 4) {
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(song.color).frame(width: proxy.size.width * progress)
                        }
                }
                .frame(height: 4)
                HStack {
                    Text(Self.time(song.duration * progress))
                    Spacer()
                    Text("-" + Self.time(song.duration * (1 - progress)))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 24)
        .animation(.easeInOut(duration: 0.35), value: song.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("再生中の曲と、地図の上の再生位置の見本")
    }

    private static func time(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 03 Automatic Recording

/// 3枚目: 歩きながらルートが伸び、曲の記録が積み重なる。補正する前の GPS の点（灰色）の中を、補正したルートが通っていく。
/// できないことも書く（誇張しない）
private struct RecordingPage: View {
    let sceneStart: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsLimits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Headline(text: "Keep moving.\nKeep listening.", japanese: "音楽を聴きながら歩く。その時間を自動で記録。")
                .padding(.top, 16)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
                let frame = OnboardingScene.recording.frame(at: timeline.date.timeIntervalSince(sceneStart),
                                                            reduceMotion: reduceMotion)
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    stat(value: "\(frame.finishedSongs)", unit: "曲")
                    stat(value: String(format: "%.1f", frame.drawn / 1000), unit: "km")
                }
                .padding(.top, 18)
                .onboardingChrome(.top)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("記録した曲 \(OnboardingWalk.songs.count)曲、\(String(format: "%.1f", OnboardingWalk.length / 1000))キロメートル")
            }
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    legend(dot: true, text: "GPSの位置")
                    legend(dot: false, text: "補正したルート")
                }
                .font(.caption)
                Text("位置情報と、iPhoneが記録している歩数・動きから、通った道を選び直します。最後まで聴いた曲だけを記録します。")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Text("地下や建物の中など位置情報が届かない場所では、ルートを正確に残せないことがあります。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("記録できる場面・できない場面") { showsLimits = true }
                    .font(.footnote.weight(.semibold))
            }
            .onboardingChrome(.bottom)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 28)
        .sheet(isPresented: $showsLimits) {
            NavigationStack {
                RecordingLimitsView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("閉じる") { showsLimits = false }
                        }
                    }
            }
        }
    }

    private func stat(value: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 34, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
            Text(unit)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private func legend(dot: Bool, text: String) -> some View {
        HStack(spacing: 6) {
            if dot {
                Circle().fill(.secondary).frame(width: 6, height: 6)
            } else {
                Capsule().fill(RoutePalette.color(at: 4)).frame(width: 18, height: 4)
            }
            Text(text).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 下の操作

/// 戻る・ページの印・次へ。Liquid Glass の対応 OS では、ガラスの操作として1つにまとめる
private struct OnboardingControls: View {
    let scene: OnboardingScene
    let canFinish: Bool
    let back: () -> Void
    let next: () -> Void
    let finish: () -> Void

    var body: some View {
        container {
            HStack(spacing: 12) {
                // 1枚目は戻る所がないので出さない（ガラスは透明にしても形が残るので、置かずに同じ幅を空ける）
                if scene == .intro {
                    Color.clear.frame(width: 48, height: 48)
                } else {
                    Button(action: back) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                            .frame(width: 48, height: 48)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassCircle()
                    .accessibilityLabel("戻る")
                }

                Spacer(minLength: 0)
                OnboardingPageDots(current: scene.rawValue, count: OnboardingScene.allCases.count)
                Spacer(minLength: 0)

                if scene == .start {
                    Button(action: finish) {
                        Text("はじめる")
                            .font(.headline)
                            .padding(.horizontal, 8)
                    }
                    .glassProminentButton()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(!canFinish)
                    .accessibilityHint(canFinish ? "" : "Apple Musicに接続すると始められます")
                } else {
                    Button(action: next) {
                        Text("次へ")
                            .font(.headline)
                            .padding(.horizontal, 8)
                    }
                    .glassProminentButton()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                }
            }
            .tint(FootnoteBrand.accent)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func container(@ViewBuilder content: () -> some View) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) { content() }
        } else {
            content()
        }
    }
}

private struct OnboardingPageDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? AnyShapeStyle(FootnoteBrand.accent) : AnyShapeStyle(.secondary.opacity(0.35)))
                    .frame(width: index == current ? 18 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count)ページ中\(current + 1)ページ目")
    }
}

/// ページの文字が占める所を、地図に知らせる（上の文字の下端・下の文字の上端。安全領域の上の端から）
struct OnboardingChrome: Equatable {
    static let space = "onboarding"
    var topEnd: CGFloat = 0
    var bottomStart: CGFloat = 0

    enum Edge { case top, bottom }

    struct Key: PreferenceKey {
        static let defaultValue = OnboardingChrome()
        static func reduce(value: inout OnboardingChrome, nextValue: () -> OnboardingChrome) {
            let next = nextValue()
            value.topEnd = max(value.topEnd, next.topEnd)
            if next.bottomStart > 0 {
                value.bottomStart = value.bottomStart > 0 ? min(value.bottomStart, next.bottomStart) : next.bottomStart
            }
        }
    }
}

extension View {
    /// この文字の位置を地図に知らせる（地図はこの文字を避けて道を収める）
    func onboardingChrome(_ edge: OnboardingChrome.Edge) -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .named(OnboardingChrome.space))
                Color.clear.preference(key: OnboardingChrome.Key.self,
                                       value: edge == .top ? OnboardingChrome(topEnd: frame.maxY)
                                                           : OnboardingChrome(bottomStart: frame.minY))
            }
        }
    }
}

/// Footnote の色（アプリのアイコンの青・青緑）
enum FootnoteBrand {
    static let accent = Color(red: 0.0, green: 0.46, blue: 0.80)
    static let turquoise = Color(red: 0.0, green: 0.66, blue: 0.70)
}
