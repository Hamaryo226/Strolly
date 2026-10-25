import CoreMotion
import SwiftUI

/// 初回起動時のイントロ。最初に「Apple Musicで始める」（ミュージックへのアクセスを許可してもらう）→ 許可されたら
/// アプリの説明 → 記録のしくみ（記録できる場面・できない場面）→ 位置情報 → 歩数と動き → 完了 の順に進む。
/// 見た目は iOS の初期設定（設定アシスタント）に合わせる: 白（ダークでは黒）の背景、上に大きな記号と見出し、
/// 色の付いた記号を添えた説明の並び、下にいっぱいの幅のボタン。
/// 各ステップで必要な設定が済むまで「次へ」は押せない（位置情報と歩数・動きは「あとで」も選べる）。
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var completed = false
    @State private var step: Step = .start
    @State private var forward = true

    enum Step: Int, CaseIterable {
        case start, welcome, limits, location, motion, done
    }

    /// 戻る先（「Apple Musicで始める」へは戻らない）
    private var previousStep: Step {
        Step(rawValue: step.rawValue - 1).map { $0 == .start ? .welcome : $0 } ?? .welcome
    }

    /// 戻るボタンを出さないステップ
    private var hidesBack: Bool { step == .start || step == .welcome || step == .done }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                page(for: step)
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        // iOS の初期設定の画面と同じく、背景はライトなら白・ダークなら黒だけにする
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - 上部（戻る・進捗）

    private var topBar: some View {
        HStack {
            Button {
                go(to: previousStep)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                    Text("戻る")
                }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .opacity(hidesBack ? 0 : 1)
            .disabled(hidesBack)
            .accessibilityLabel("戻る")

            Spacer()
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }

    private func go(to next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(.snappy(duration: 0.35)) { step = next }
    }

    @ViewBuilder
    private func page(for step: Step) -> some View {
        switch step {
        case .start:
            StartStep { go(to: .welcome) }
        case .welcome:
            WelcomeStep { go(to: .limits) }
        case .limits:
            LimitsStep { go(to: .location) }
        case .location:
            LocationStep { go(to: .motion) }
        case .motion:
            MotionStep { go(to: .done) }
        case .done:
            DoneStep { completed = true }
        }
    }
}

// MARK: - 0. Apple Musicで始める

/// イントロの前に、Apple Music で使うことを決め、ミュージックへのアクセスを許可してもらう。許可されたらイントロへ
private struct StartStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var isAsking = false

    private var isDenied: Bool {
        model.musicAccessStatus == .denied || model.musicAccessStatus == .restricted
    }

    var body: some View {
        OnboardingPage(primaryTitle: isDenied ? "設定を開く" : "Apple Musicで始める",
                       primaryAction: isDenied ? openSettings : start,
                       primaryShowsAppleMusicIcon: !isDenied,
                       isBusy: isAsking) {
            Spacer(minLength: 40)
            // このアプリのアイコン（ホーム画面と同じ角丸。Apple Music のアイコンは下のボタンに付ける）
            Image("AppIconImage")
                .resizable()
                .frame(width: 112, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 112 * 0.2237, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 112 * 0.2237, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                }
                .padding(.top, 24)
                .accessibilityHidden(true)
            Text("Footnote")
                .font(.largeTitle.bold())
            Text("Apple Musicで聴いた曲を、歩いた道に残します。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if isDenied {
                StatusBanner(kind: .warning, text: "ミュージックへのアクセスが許可されていません。設定 > Footnote でオンにしてください。")
            }
            InstructionCard(title: "Footnoteが読み取るもの") {
                InstructionLine(symbol: "play.circle", text: "再生中の曲と再生位置")
                InstructionLine(symbol: "square.stack", text: "曲のジャケット・アルバム・アーティストの情報")
            }
            .padding(.top, 8)
        }
        .animation(.snappy(duration: 0.3), value: isDenied)
    }

    private func start() {
        isAsking = true
        Task {
            if model.musicAccessStatus != .authorized { await model.requestMusicAccess() }
            isAsking = false
            if model.musicAccessStatus == .authorized { next() }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

// MARK: - 1. ようこそ

private struct WelcomeStep: View {
    let next: () -> Void

    var body: some View {
        OnboardingPage(primaryTitle: "はじめる", primaryAction: next) {
            HeroIcon(symbol: "map.fill", badge: "music.note")
            Text("聴いた曲を、\n歩いた道に残す")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("移動中に聴いた曲が、地図のどこで流れていたかを記録します。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            GlassSection {
                FeatureRow(symbol: "figure.walk", tint: .blue,
                           title: "一度許可すれば、あとは歩くだけ",
                           detail: "記録ボタンはありません。アプリを開いていなくても、聴いた曲と歩いた道を記録し続けます。")
                FeatureRow(symbol: "checkmark.circle.fill", tint: .green,
                           title: "最初から最後まで聴いた曲だけ",
                           detail: "スキップした曲や、大きくシークした曲は記録しません。一時停止や数秒のシークは大丈夫です。")
                FeatureRow(symbol: "slider.horizontal.below.rectangle", tint: .orange,
                           title: "シークバーと地図が連動",
                           detail: "曲のどの部分をどこで聴いていたかが分かります。")
            }
            .padding(.top, 8)
        }
    }
}

// MARK: - 2. 記録のしくみ

private struct LimitsStep: View {
    let next: () -> Void

    var body: some View {
        OnboardingPage(primaryTitle: "次へ", primaryAction: next) {
            HeroIcon(symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", tint: .teal)
            Text("記録できる場面と\nできない場面")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("iPhoneの位置情報が届かない場所では、ルートを正確に残せません。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            GlassSection(title: "補って記録する") {
                ForEach(RecordingLimits.supplemented) { FeatureRow(symbol: $0.symbol, tint: .teal, title: $0.title, detail: $0.detail) }
            }
            GlassSection(title: "記録できない") {
                ForEach(RecordingLimits.unsupported) { FeatureRow(symbol: $0.symbol, tint: .orange, title: $0.title, detail: $0.detail) }
            }
            Text("あとで設定からも確かめられます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 3. 位置情報

private struct LocationStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model

    private var permission: LocationPermission { model.locationPermission }

    var body: some View {
        OnboardingPage(primaryTitle: primaryTitle, primaryAction: primaryAction,
                       secondaryTitle: permission.state == .ready
                           ? (permission.isAlways ? nil : "このまま次へ") : "あとで設定する",
                       secondaryAction: next) {
            HeroIcon(symbol: "location.fill")
            Text("位置情報を使います")
                .font(.largeTitle.bold())
            Text("歩いたルートを、アプリを開いていないときも記録し続けるために使います。記録したルートはこのiPhoneに保存されます。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            switch permission.state {
            case .notDetermined:
                InstructionCard(title: "次に出る確認では") {
                    InstructionLine(number: 1, text: "「Appの使用中は許可」を選ぶ")
                    InstructionLine(number: 2, text: "左上の「正確な位置情報」はオンのまま")
                    InstructionLine(number: 3, text: "続けて出る確認で「“常に許可”に変更」を選ぶ")
                }
                Text("「常に許可」にすると、iOSにアプリを終了されても移動したときに記録が再開し、Dynamic Islandに位置情報の表示も出ません。何も再生していない間は位置情報の取得を止めて電池を節約します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .ready where permission.isAlways:
                StatusBanner(kind: .ok, text: "位置情報が「常に」使えるようになりました")
            case .ready:
                StatusBanner(kind: .ok, text: "位置情報が使えるようになりました")
                Text("このままでも記録できますが、アプリが終了すると記録が止まります。続けるには「常に許可」に変更してください。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .reducedAccuracy:
                StatusBanner(kind: .warning, text: "「正確な位置情報」がオフです")
                InstructionCard(title: "設定アプリで次のように変更してください") {
                    InstructionLine(number: 1, text: "「位置情報」を開く")
                    InstructionLine(number: 2, text: "「正確な位置情報」をオンにする")
                }
                Text("オフのままだと数km単位のおおまかな位置しか分からず、曲ごとのルートを記録できません。記録を始めるときに、その記録の間だけ正確な位置情報を使う確認を出すこともできます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .denied:
                StatusBanner(kind: .warning, text: "位置情報が許可されていません")
                InstructionCard(title: "設定アプリで次のように変更してください") {
                    InstructionLine(number: 1, text: "「位置情報」を開く")
                    InstructionLine(number: 2, text: "「常に」を選ぶ")
                    InstructionLine(number: 3, text: "「正確な位置情報」をオンにする")
                }
            case .restricted:
                StatusBanner(kind: .warning,
                             text: "スクリーンタイムなどの制限で、このiPhoneでは位置情報を使えません")
            }
        }
        // 許可の答えが返ってきたら、案内とボタンの文言をなめらかに切り替える
        .animation(.snappy(duration: 0.3), value: permission.state)
        .animation(.snappy(duration: 0.3), value: permission.isAlways)
    }

    private var primaryTitle: String {
        switch permission.state {
        case .notDetermined: return "位置情報の利用を許可"
        case .ready where !permission.isAlways: return "「常に許可」に変更"
        case .ready, .restricted: return "次へ"
        case .denied, .reducedAccuracy: return "設定を開く"
        }
    }

    private func primaryAction() {
        switch permission.state {
        case .notDetermined: permission.request()
        case .ready where !permission.isAlways: permission.requestAlways()
        case .ready, .restricted: next()
        case .denied, .reducedAccuracy: permission.openSettings()
        }
    }
}

// MARK: - 4. 歩数と動き

/// 動きと運動の許可。なくても記録はできる（ルートの補正が少し粗くなるだけ）ので、あとでも選べる
private struct MotionStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        OnboardingPage(primaryTitle: primaryTitle, primaryAction: primaryAction,
                       secondaryTitle: model.motionAuthorization == .notDetermined && model.isMotionAvailable
                           ? "あとで設定する" : nil,
                       secondaryAction: next, isBusy: isAsking) {
            HeroIcon(symbol: "figure.walk", tint: .orange)
            Text("歩数と動きを使います")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("iPhoneが記録している歩数と動きを読み、位置情報だけでは分からないところを補います。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            GlassSection {
                FeatureRow(symbol: "point.topleft.down.to.point.bottomright.curvepath", tint: .orange,
                           title: "通った道を選ぶ",
                           detail: "位置があまり届かなかった曲も、実際に歩いた距離に合う道でつなぎます。")
                FeatureRow(symbol: "figure.stand", tint: .orange, title: "止まっていた時間",
                           detail: "立ち止まって聴いた曲は、GPSが揺れてもその場所に留めます。")
                FeatureRow(symbol: "car.fill", tint: .orange, title: "乗り物と徒歩を見分ける",
                           detail: "乗り物の区間を歩く道に合わせたり、歩いた区間を電車と間違えたりしません。")
            }

            switch model.motionAuthorization {
            case .authorized:
                StatusBanner(kind: .ok, text: "歩数と動きが使えるようになりました")
            case .denied:
                StatusBanner(kind: .warning, text: "「モーションとフィットネス」が許可されていません")
                Text("このままでも記録できます。あとで設定アプリの「Footnote」から許可できます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .restricted:
                StatusBanner(kind: .warning, text: "制限で、このiPhoneでは歩数と動きを使えません")
            default:
                Text("新しく計り続けることはしないので、電池はほとんど使いません。データはこのiPhoneの中だけで使います。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .animation(.snappy(duration: 0.3), value: model.motionAuthorization)
    }

    private var primaryTitle: String {
        model.motionAuthorization == .notDetermined && model.isMotionAvailable ? "歩数と動きの利用を許可" : "次へ"
    }

    private func primaryAction() {
        guard model.motionAuthorization == .notDetermined, model.isMotionAvailable else { return next() }
        isAsking = true
        Task {
            await model.requestMotionAuthorization()
            isAsking = false
        }
    }
}

// MARK: - 5. 完了

private struct DoneStep: View {
    let finish: () -> Void

    var body: some View {
        OnboardingPage(primaryTitle: "地図をひらく", primaryAction: finish) {
            HeroIcon(symbol: "checkmark", tint: .green)
            Text("準備ができました")
                .font(.largeTitle.bold())
            Text("Apple Musicで曲を流して歩くと、聴き終えた曲から地図にルートが現れます。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            GlassSection {
                FeatureRow(symbol: "gearshape.fill", tint: .gray,
                           title: "設定はホームの右上から",
                           detail: "常時記録のオン・オフ、ルートの補正、歌詞、再生履歴を確かめられます。")
                FeatureRow(symbol: "waveform", tint: .pink,
                           title: "クロスフェードを使っている場合",
                           detail: "設定で、ミュージックアプリと同じ秒数にしてください。")
                FeatureRow(symbol: "play.circle.fill", tint: .accentColor,
                           title: "再生中のバーからプレイヤーへ",
                           detail: "地図の下のバーをタップすると、曲の操作・歌詞・次に再生を開けます。")
            }
            .padding(.top, 8)
        }
    }
}

// MARK: - 共通部品

/// 上に内容、下にボタンを置く1ページ分のレイアウト。内容が長い端末ではスクロールする
private struct OnboardingPage<Content: View>: View {
    var primaryTitle: String
    var primaryAction: () -> Void
    /// ボタンの左に Apple Music の公式のアイコンを添える（「Apple Musicで始める」）
    var primaryShowsAppleMusicIcon = false
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?
    var isBusy = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 18) {
                    content
                }
                .padding(.horizontal, 32)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // ボタンの手前で、続きがあることが分かるようにやわらかく消す
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                }
            }

            VStack(spacing: 4) {
                if primaryShowsAppleMusicIcon {
                    AppleMusicStartButton(title: primaryTitle, isBusy: isBusy, action: primaryAction)
                } else {
                    Button(action: primaryAction) {
                        ZStack {
                            Text(primaryTitle).opacity(isBusy ? 0 : 1)
                            if isBusy { ProgressView().tint(.white) }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .glassProminentButton()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(isBusy)
                }

                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .font(.subheadline)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .frame(maxWidth: 520)
        }
    }
}

/// 「Apple Musicで始める」のボタン。Apple Music Identity Guidelines に合わせる:
/// - アイコンは Apple の公式の色のアイコンをそのまま（形・色を変えない、影や光彩を付けない）。小さい大きさ向けの版を使う
/// - アイコンの周りは、アイコンの高さの 1/10 以上あける（ほかの文字や縁に近づけない）
/// - 「Apple Music」は英語のまま書く（ボタンの文言で訳さない）
/// - ボタンは黒（ダークモードでは白）の無地。色のアイコンが背景に溶けず、はっきり見える
private struct AppleMusicStartButton: View {
    let title: String
    let isBusy: Bool
    let action: () -> Void

    /// アイコンの大きさ（ポイント）。ガイドラインの最小（30px）より大きく
    private let iconSize: CGFloat = 28

    var body: some View {
        Button(action: action) {
            ZStack {
                HStack(spacing: iconSize * 0.4) {
                    AppleMusicMark(size: iconSize)
                        .padding(iconSize / 10)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.headline)
                }
                .opacity(isBusy ? 0 : 1)
                if isBusy { ProgressView().tint(Color(uiColor: .systemBackground)) }
            }
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.primary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(AppleMusicStartButtonStyle())
        .disabled(isBusy)
        .accessibilityLabel(title)
    }
}

/// 押している間だけ少し薄くする（アイコンそのものは変えない）
private struct AppleMusicStartButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 見出しの上の大きな記号。初期設定の画面と同じく、色の付いた記号をそのまま大きく置く
private struct HeroIcon: View {
    let symbol: String
    var badge: String?
    var tint: Color = .accentColor

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: symbol)
                .font(.system(size: 64, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .frame(width: 96, height: 96)
            if let badge {
                Image(systemName: badge)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .offset(x: 6, y: 4)
            }
        }
        .padding(.top, 12)
        .accessibilityHidden(true)
    }
}

private struct FeatureRow: View {
    let symbol: String
    var tint: Color = .accentColor
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 説明の並び（見出しは任意）。初期設定の画面と同じく、枠を付けずに並べる
private struct GlassSection<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

private struct InstructionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct InstructionLine: View {
    var number: Int?
    var symbol: String?
    let text: String

    init(number: Int, text: String) {
        self.number = number
        self.text = text
    }

    init(symbol: String, text: String) {
        self.symbol = symbol
        self.text = text
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let number {
                    Text("\(number)")
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.accentColor, in: Circle())
                } else if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 22, height: 22)
                }
            }
            Text(text).font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct StatusBanner: View {
    enum Kind { case ok, warning }
    let kind: Kind
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: kind == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(kind == .ok ? Color.green : Color.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background((kind == .ok ? Color.green : Color.orange).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
