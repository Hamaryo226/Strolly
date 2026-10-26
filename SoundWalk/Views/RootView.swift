import SoundWalkCore
import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var showsMusicResearch = ProcessInfo.processInfo.arguments.contains("--music-research")
    @State private var showsPlayerAppearance = DemoSettings.isPlayerAppearanceDemo
    #endif

    /// 準備ができたら、ホーム・地図・Apple Music のタブ（タブ・ページごとに自分の NavigationStack を持つ）
    private var isReady: Bool {
        #if DEBUG
        if DemoSettings.isPlayerAppearanceDemo, case .ready = model.account { return true }
        #endif
        if onboardingCompleted, case .ready = model.account { return true }
        return false
    }

    var body: some View {
        Group {
            if isReady {
                // iOS 26 からはミュージックアプリと同じ下のタブバー、それより前は横に送るページ
                if #available(iOS 26.0, *) {
                    AppTabs()
                } else {
                    AppPager()
                }
            } else {
                NavigationStack {
                    Group {
                        if onboardingCompleted {
                            main
                        } else {
                            OnboardingView()
                                .portraitLocked()
                        }
                    }
                }
            }
        }
        .transition(.opacity)
        // 操作の失敗などの知らせは、どの画面・シートの上にも上から出す（`TopBanner`）
        .topBannerHost()
        #if DEBUG
        .sheet(isPresented: $showsMusicResearch) {
            NavigationStack { ResearchMusicView() }
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showsPlayerAppearance) {
            PlayerSheet(onClose: { showsPlayerAppearance = false })
                .presentationBackground(.clear)
        }
        #endif
        // 記録の失敗（再生情報が取れない・保存できない）も、どの画面にいても上から知らせる
        .onChange(of: model.coordinator.lastError) { _, error in
            if let error { TopBanner.shared.error(error) }
        }
        // イントロ→地図、ログイン→地図などの切り替えはクロスフェードで
        .animation(.smooth(duration: 0.35), value: onboardingCompleted)
        .animation(.smooth(duration: 0.35), value: model.account)
        .task { await model.refreshAccount() }
        // 常時記録: 前面に戻ったとき・イントロを終えたとき・許可が変わったときに記録を再開する
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { AppEventLog.record(phase == .active ? "foreground" : "background") }
            guard phase == .active else { return }
            model.coordinator.appBecameActive()
            // 日付が変わってから開いたときは、前の日の足跡を消す
            model.coordinator.refreshTrailIfNewDay()
            // 設定アプリで動きと運動の許可を変えて戻ってきたとき
            model.refreshMotionAuthorization()
            // 前に曲を聴いた場所の見張りを、今いる所の近くに合わせる
            PlaceMemories.shared.refresh()
            Task { await model.resumeRecordingIfNeeded() }
        }
        .onChange(of: onboardingCompleted) { Task { await model.resumeRecordingIfNeeded() } }
        .onChange(of: model.locationPermission.authorization) {
            Task { await model.resumeRecordingIfNeeded() }
        }
    }

    /// イントロを終えた後。ミュージックへのアクセスがないときなどはここで個別の画面を出す
    private var main: some View {
        Group {
            accountScreen
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var accountScreen: some View {
        switch model.account {
        case .checking:
            ProgressView()
        case .needsMusicAccess:
            MusicAccessView()
        case .ready:
            // ふだんは body で AppPager を出すので、ここには来ない
            AppPager()
        }
    }
}

/// ミュージックへのアクセスが許可されていないとき
private struct MusicAccessView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label("ミュージックへのアクセス", systemImage: "music.note")
        } description: {
            Text("Apple Music の曲を再生し、聴いた曲を記録するために、アクセスを許可してください。")
        } actions: {
            if model.musicAccessStatus == .notDetermined {
                Button("アクセスを許可") { Task { await model.requestMusicAccess() } }
                    .glassProminentButton()
            } else {
                Button("設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .glassProminentButton()
            }
        }
        .navigationTitle("Footnote")
    }
}
