import SoundWalkCore
import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @Environment(\.scenePhase) private var scenePhase
    /// 裏に回った時刻（長く眠ったあとに戻ったかを見る）
    @State private var backgroundAt: Date?
    /// 画面を作り直すための目印（長く眠ったあとに戻ったとき、新しくして画面全体を描き直す）
    @State private var renderID = UUID()
    /// これより長く裏にいたら、戻ったときに読み直して画面を作り直す（開発中は `--reload-after <秒>` で短くして試せる）
    static var reloadAfter: TimeInterval {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--reload-after"), index + 1 < arguments.count,
           let seconds = TimeInterval(arguments[index + 1]) { return seconds }
        #endif
        return 10 * 60
    }
    #if DEBUG
    @State private var showsHomeSettings = ProcessInfo.processInfo.arguments.contains("--home-settings-demo")
    @State private var showsPlayerAppearance = DemoSettings.isPlayerAppearanceDemo
    @State private var appearanceArtist: ArtistRef?
    #endif

    /// 準備ができたら、ホーム・地図・Apple Music のタブ（タブ・ページごとに自分の NavigationStack を持つ）
    private var isReady: Bool {
        #if DEBUG
        if DemoSettings.isAppearanceDemo, case .ready = model.account { return true }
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
        // 長く眠ったあとに戻ったときは、止まったままの部品（地図・動画・時計など）を残さないよう、画面全体を作り直す
        .id(renderID)
        .transition(.opacity)
        // 操作の失敗などの知らせは、どの画面・シートの上にも上から出す（`TopBanner`）
        .topBannerHost()
        #if DEBUG
        .sheet(isPresented: $showsHomeSettings) {
            NavigationStack { HomeRecordingSettings() }
        }
        .fullScreenCover(isPresented: $showsPlayerAppearance) {
            PlayerSheet(onClose: { showsPlayerAppearance = false })
                .presentationBackground(.clear)
        }
        .task {
            guard let artist = DemoSettings.artistAppearance else { return }
            // 親画面が縦向きになってから提示する。横向きの提示途中で回すとUIKitの変換が残ることがある。
            OrientationLock.lockPortrait()
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { OrientationLock.unlock(); return }
            appearanceArtist = artist
        }
        .fullScreenCover(item: $appearanceArtist, onDismiss: { OrientationLock.unlock() }) { artist in
            NavigationStack {
                ArtistPage(artist: artist)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("閉じる") { appearanceArtist = nil }
                        }
                    }
            }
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
        #if DEBUG
        // 共有の画像の見本を書き出す（`--share-card-demo`）
        .task { await ShareCardDemo.run() }
        .task { await PhotoVideoShareDemo.run() }
        .task { await ArtworkGlassDemo.run() }
        #endif
        // 常時記録: 前面に戻ったとき・イントロを終えたとき・許可が変わったときに記録を再開する
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { AppEventLog.record(phase == .active ? "foreground" : "background") }
            if phase == .background { backgroundAt = Date() }
            guard phase == .active else { return }
            let away = backgroundAt.map { Date().timeIntervalSince($0) } ?? 0
            backgroundAt = nil
            let reloads = away >= Self.reloadAfter
            if reloads {
                AppEventLog.record("reloadAfterSleep", "s=\(Int(away))")
                // 作り直したあとも、最後に開いていたタブ・ページ・プレイヤーへ戻す（`NavigationMemory`）
                NavigationMemory.shared.beginRestore()
                renderID = UUID()
            }
            // 戻ってすぐの1コマを描くのを待たせないよう、読み直しは次の回に回す
            Task {
                await Task.yield()
                model.coordinator.appBecameActive()
                // 点くんが、その日はじめて開いたときに季節の曲を集めたプレイリストを提案する（立ち上げの読み込みが落ち着いてから）
                if onboardingCompleted {
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        await TenkunSeasonal.proposeIfNeeded()
                    }
                }
                // 日付が変わってから開いたときは、前の日の足跡を消す
                model.coordinator.refreshTrailIfNewDay()
                // 長く眠ったあとは、今日の足跡と、ミュージックの状態（今の曲・契約）も読み直す
                if reloads {
                    model.coordinator.reloadTodayTrail()
                    await model.refreshAccount()
                }
                // 設定アプリで動きと運動の許可を変えて戻ってきたとき
                model.refreshMotionAuthorization()
                // 前に曲を聴いた場所の見張りを、今いる所の近くに合わせる
                PlaceMemories.shared.refresh()
                await model.resumeRecordingIfNeeded()
            }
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
        .navigationTitle("Strolly")
    }
}
