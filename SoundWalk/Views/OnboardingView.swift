import SwiftUI

/// 初回起動時のイントロ。アプリの説明 → 位置情報 → Spotifyの開発者アプリ → ログイン → 完了 の順に進む。
/// 各ステップで必要な設定が済むまで「次へ」は押せない（位置情報だけは「あとで」も選べる）。
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var completed = false
    @State private var step: Step = .welcome
    @State private var forward = true

    enum Step: Int, CaseIterable {
        case welcome, location, spotifyApp, spotifyLogin, done
    }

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
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - 上部（戻る・進捗）

    private var topBar: some View {
        HStack {
            Button {
                go(to: Step(rawValue: step.rawValue - 1) ?? .welcome)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .opacity(step == .welcome || step == .done ? 0 : 1)
            .disabled(step == .welcome || step == .done)
            .accessibilityLabel("戻る")

            Spacer()
            StepDots(current: step.rawValue, total: Step.allCases.count)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 8)
    }

    private func go(to next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(.snappy(duration: 0.35)) { step = next }
    }

    @ViewBuilder
    private func page(for step: Step) -> some View {
        switch step {
        case .welcome:
            WelcomeStep { go(to: .location) }
        case .location:
            LocationStep { go(to: .spotifyApp) }
        case .spotifyApp:
            SpotifyAppStep { go(to: .spotifyLogin) }
        case .spotifyLogin:
            SpotifyLoginStep { go(to: .done) }
        case .done:
            DoneStep { completed = true }
        }
    }
}

// MARK: - 1. ようこそ

private struct WelcomeStep: View {
    let next: () -> Void

    var body: some View {
        OnboardingPage(primaryTitle: "はじめる", primaryAction: next) {
            HeroIcon(symbol: "map.fill", badge: "music.note")
            Text("聴いた曲を、歩いた道に残す")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text("移動中に聴いた曲が、地図のどこで流れていたかを記録します。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 18) {
                FeatureRow(symbol: "figure.walk",
                           title: "記録を開始して歩くだけ",
                           detail: "画面を消してポケットに入れても記録は続きます。")
                FeatureRow(symbol: "checkmark.circle",
                           title: "最初から最後まで聴いた曲だけ",
                           detail: "スキップやシークバーを動かした曲は記録しません。一時停止はOKです。")
                FeatureRow(symbol: "slider.horizontal.below.rectangle",
                           title: "シークバーと地図が連動",
                           detail: "曲のどの部分をどこで聴いていたかが分かります。")
            }
            .padding(.top, 8)
        }
    }
}

// MARK: - 2. 位置情報

private struct LocationStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model

    private var permission: LocationPermission { model.locationPermission }

    var body: some View {
        OnboardingPage(primaryTitle: primaryTitle, primaryAction: primaryAction,
                       secondaryTitle: permission.state == .ready ? nil : "あとで設定する",
                       secondaryAction: next) {
            HeroIcon(symbol: "location.fill")
            Text("位置情報を使います")
                .font(.title2.bold())
            Text("歩いたルートを記録するために使います。記録したルートはこのiPhoneに保存されます。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            switch permission.state {
            case .notDetermined:
                InstructionCard(title: "次に出る確認では") {
                    InstructionLine(number: 1, text: "「Appの使用中は許可」を選ぶ")
                    InstructionLine(number: 2, text: "左上の「正確な位置情報」はオンのまま")
                }
                Text("「常に許可」は必要ありません。記録中は画面上部に位置情報の表示が出ます。「1度だけ許可」を選ぶと、次に起動したときにまた確認が出ます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .ready:
                StatusBanner(kind: .ok, text: "位置情報が使えるようになりました")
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
                    InstructionLine(number: 2, text: "「このAppの使用中」を選ぶ")
                    InstructionLine(number: 3, text: "「正確な位置情報」をオンにする")
                }
            case .restricted:
                StatusBanner(kind: .warning,
                             text: "スクリーンタイムなどの制限で、このiPhoneでは位置情報を使えません")
            }
        }
    }

    private var primaryTitle: String {
        switch permission.state {
        case .notDetermined: return "位置情報の利用を許可"
        case .ready, .restricted: return "次へ"
        case .denied, .reducedAccuracy: return "設定を開く"
        }
    }

    private func primaryAction() {
        switch permission.state {
        case .notDetermined: permission.request()
        case .ready, .restricted: next()
        case .denied, .reducedAccuracy: permission.openSettings()
        }
    }
}

// MARK: - 3. Spotifyの開発者アプリ

private struct SpotifyAppStep: View {
    let next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("Spotifyの準備")
                .font(.title2.bold())
                .padding(.top, 8)
            ClientIDSetupView(onSaved: next)
                .scrollContentBackground(.hidden)
        }
    }
}

// MARK: - 4. ログイン

private struct SpotifyLoginStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isLoggingIn = false

    private var isReady: Bool {
        if case .ready = model.account { return true }
        return false
    }

    var body: some View {
        OnboardingPage(primaryTitle: isReady ? "次へ" : "Spotifyでログイン",
                       primaryAction: isReady ? next : login,
                       isBusy: isLoggingIn) {
            HeroIcon(symbol: "music.note.list")
            Text("Spotifyにログイン")
                .font(.title2.bold())
            Text("さきほど開発者アプリを作ったのと同じSpotifyアカウントでログインしてください。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if case .ready(let name) = model.account {
                StatusBanner(kind: .ok, text: name.map { "\($0) としてログインしました" } ?? "ログインしました")
            } else if model.account == .notPremium {
                StatusBanner(kind: .warning, text: "Spotify Premiumのアカウントが必要です")
            } else if let error = model.authError {
                StatusBanner(kind: .warning, text: error)
            }

            InstructionCard(title: "SoundWalkが読み取るもの") {
                InstructionLine(symbol: "play.circle", text: "再生中の曲と再生位置")
                InstructionLine(symbol: "person.circle", text: "アカウントの表示名")
            }
        }
    }

    private func login() {
        isLoggingIn = true
        Task {
            await model.login()
            isLoggingIn = false
            if isReady { next() }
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
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 18) {
                FeatureRow(symbol: "record.circle",
                           title: "先に「記録を開始」",
                           detail: "記録を始める前から流れていた曲は、途中からになるので記録されません。記録を開始してから再生してください。")
                FeatureRow(symbol: "waveform",
                           title: "クロスフェードを使っている場合",
                           detail: "右上の一覧ボタンから、Spotifyと同じ秒数を設定してください。")
                FeatureRow(symbol: "road.lanes",
                           title: "ルートは道に沿って補正",
                           detail: "補正のため、ルートの区切りの座標をAppleの地図サービスに送ります。設定でオフにできます。")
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
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?
    var isBusy = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    content
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 4) {
                Button(action: primaryAction) {
                    ZStack {
                        Text(primaryTitle).opacity(isBusy ? 0 : 1)
                        if isBusy { ProgressView().tint(.white) }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(isBusy)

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

private struct HeroIcon: View {
    let symbol: String
    var badge: String?
    var tint: Color = .accentColor

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 88, height: 88)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            if let badge {
                Image(systemName: badge)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(.background, in: Circle())
                    .overlay(Circle().stroke(tint.opacity(0.3), lineWidth: 1))
                    .offset(x: 8, y: 8)
            }
        }
        .padding(.bottom, 8)
        .accessibilityHidden(true)
    }
}

private struct FeatureRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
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
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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

private struct StepDots: View {
    let current: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: index == current ? 20 : 7, height: 7)
            }
        }
        .animation(.snappy, value: current)
        .accessibilityElement()
        .accessibilityLabel("\(total)ステップ中\(current + 1)ステップ目")
    }
}
