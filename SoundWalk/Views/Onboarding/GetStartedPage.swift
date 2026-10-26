import MusicKit
import SwiftUI

/// 4枚目: Apple Music・位置情報・モーションとフィットネスの許可。今の許可の状態を読んで出し、
/// 状態ごとに次にすること（許可・「常に」への変更・設定アプリ）を1つだけ出す。
/// Apple Music は必須（再生と記録に要る）。位置情報は記録に要るが、ここではあとでもよい（記録を始めるときにも確かめる）。
/// 歩数と動きは任意（なくても記録できる。補正が少し粗くなるだけ）
struct GetStartedPage: View {
    @Binding var musicStatus: MusicAuthorization.Status
    /// 上の地図の帯の高さ（安全領域の下から）
    let mapBand: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAskingMusic = false
    @State private var isAskingMotion = false
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 36

    private var location: LocationPermission { model.locationPermission }

    var body: some View {
        // 上の帯は地図（OnboardingView が置く）。文字は帯の下だけでスクロールし、地図に重ならない
        VStack(spacing: 0) {
            Color.clear.frame(height: mapBand)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Connect to begin.")
                            .font(OnboardingType.headline(headlineSize))
                            .tracking(-0.6)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                        Text("Apple Musicと必要なアクセス権限を設定。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 24)

                    VStack(spacing: 0) {
                        musicRow
                        Divider().padding(.leading, 28)
                        locationRow
                        Divider().padding(.leading, 28)
                        motionRow
                    }
                    .padding(.top, 18)

                    Text("位置情報と歩数・動きは、このiPhoneの中だけで使います。記録したルートもこのiPhoneに保存されます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 28)
                        .padding(.top, 14)
                        .padding(.bottom, 16)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // 設定アプリから戻ってきたら、許可の状態を読み直す
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            musicStatus = MusicAuthorization.currentStatus
            model.refreshMotionAuthorization()
        }
        .animation(.snappy(duration: 0.3), value: musicStatus)
        .animation(.snappy(duration: 0.3), value: location.state)
        .animation(.snappy(duration: 0.3), value: location.isAlways)
        .animation(.snappy(duration: 0.3), value: model.motionAuthorization)
    }

    // MARK: - Apple Music

    private var musicRow: some View {
        PermissionRow(requirement: "必須", detail: musicDetail, isDone: musicStatus == .authorized,
                      actionTitle: musicActionTitle, isBusy: isAskingMusic, action: musicAction) {
            AppleMusicWordmark(size: 17)
        }
    }

    private var musicDetail: String {
        switch musicStatus {
        case .authorized:
            "接続しました。再生中の曲と再生位置、ジャケットなどの曲の情報を読み取ります。"
        case .denied, .restricted:
            "アクセスが許可されていません。設定アプリの「Footnote」で「メディアとApple Music」をオンにしてください。"
        default:
            "再生中の曲と再生位置、ジャケットなどの曲の情報を読み取ります。アプリの中で曲を再生するには、Apple Musicのメンバーシップが必要です。"
        }
    }

    private var musicActionTitle: String? {
        switch musicStatus {
        case .authorized: nil
        case .denied, .restricted: "設定を開く"
        default: "接続"
        }
    }

    private func musicAction() {
        switch musicStatus {
        case .denied, .restricted:
            location.openSettings()
        default:
            isAskingMusic = true
            Task {
                await model.requestMusicAccess()
                musicStatus = MusicAuthorization.currentStatus
                isAskingMusic = false
            }
        }
    }

    // MARK: - 位置情報

    private var locationRow: some View {
        PermissionRow(requirement: "推奨", detail: locationDetail,
                      isDone: location.state == .ready && location.isAlways,
                      actionTitle: locationActionTitle, isBusy: false, action: locationAction) {
            Text("位置情報").font(.headline)
        }
    }

    private var locationDetail: String {
        switch location.state {
        case .notDetermined:
            "歩いたルートを記録します。確認では「アプリの使用中は許可」を選び、「正確な位置情報」はオンのままにしてください。"
        case .ready where location.isAlways:
            "「常に」になっています。アプリを開いていないときも、移動したときに記録を再開します。"
        case .ready:
            "「使用中のみ」です。このままでも記録できますが、アプリが終了すると記録が止まります。「常に」にすると、移動したときに記録を再開します。"
        case .reducedAccuracy:
            "「正確な位置情報」がオフで、数km単位のおおまかな位置しか分かりません。設定アプリの「位置情報」で「正確な位置情報」をオンにしてください。"
        case .denied:
            "許可されていません。設定アプリの「位置情報」で「常に」を選び、「正確な位置情報」をオンにしてください。"
        case .restricted:
            "スクリーンタイムなどの制限で、このiPhoneでは位置情報を使えません。"
        }
    }

    private var locationActionTitle: String? {
        switch location.state {
        case .notDetermined: "許可"
        case .ready where location.isAlways: nil
        case .ready: location.didAskAlways ? "設定を開く" : "常に許可"
        case .reducedAccuracy, .denied: "設定を開く"
        case .restricted: nil
        }
    }

    private func locationAction() {
        switch location.state {
        case .notDetermined: location.request()
        case .ready: location.requestAlways()
        case .reducedAccuracy, .denied: location.openSettings()
        case .restricted: break
        }
    }

    // MARK: - モーションとフィットネス

    private var motionRow: some View {
        PermissionRow(requirement: "任意", detail: motionDetail,
                      isDone: model.isMotionAvailable && model.motionAuthorization == .authorized,
                      actionTitle: motionActionTitle, isBusy: isAskingMotion, action: motionAction) {
            Text("モーションとフィットネス").font(.headline)
        }
    }

    private var motionDetail: String {
        guard model.isMotionAvailable else { return "このiPhoneでは使えません。位置情報だけで記録します。" }
        return switch model.motionAuthorization {
        case .authorized:
            "iPhoneが記録している歩数と動きから、通った道や止まっていた時間を補います。"
        case .denied:
            "許可されていません。なくても記録できます。あとで設定アプリの「Footnote」から許可できます。"
        case .restricted:
            "制限で、このiPhoneでは使えません。位置情報だけで記録します。"
        default:
            "iPhoneが記録している歩数と動きから、通った道や止まっていた時間を補います。なくても記録できます。"
        }
    }

    private var motionActionTitle: String? {
        guard model.isMotionAvailable else { return nil }
        switch model.motionAuthorization {
        case .notDetermined: return "許可"
        case .denied: return "設定を開く"
        default: return nil
        }
    }

    private func motionAction() {
        if model.motionAuthorization == .denied { return location.openSettings() }
        isAskingMotion = true
        Task {
            await model.requestMotionAuthorization()
            isAskingMotion = false
        }
    }
}

/// 許可の1行。名前・必須かどうか・今の状態の説明と、右に次にすること（済んでいれば印）
private struct PermissionRow<Title: View>: View {
    let requirement: String
    let detail: String
    let isDone: Bool
    let actionTitle: String?
    let isBusy: Bool
    let action: () -> Void
    @ViewBuilder var title: Title

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                    Text(requirement)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(requirement == "必須" ? FootnoteBrand.accent : .secondary)
                }
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Group {
                if isDone {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(FootnoteBrand.turquoise)
                        .accessibilityLabel("設定済み")
                        .transition(.scale.combined(with: .opacity))
                } else if isBusy {
                    ProgressView()
                } else if let actionTitle {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .glassButton()
                        .buttonBorderShape(.capsule)
                        .tint(FootnoteBrand.accent)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }
}
