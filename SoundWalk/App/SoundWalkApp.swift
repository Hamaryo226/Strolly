import SwiftData
import SwiftUI
import UIKit
import UserNotifications

@main
struct SoundWalkApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var startup = ApplicationStartup.shared
    @State private var lifecycle = ApplicationLifecycle()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false

    var body: some Scene {
        WindowGroup {
            if let services = startup.services {
                RootView()
                    .modelContainer(services.container)
                    .environment(services.model)
                    .modifier(MotionSettingsProvider())
            } else if startup.isOpening {
                ProgressView("記録を読み込み中")
            } else {
                ContentUnavailableView {
                    Label("記録データを開けません", systemImage: "externaldrive.badge.exclamationmark")
                } actions: {
                    Button("もう一度読み込む") { startup.retry() }
                        .glassProminentButton()
                        .accessibilityIdentifier("storage.retry")
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if let model = startup.services?.model { lifecycle.update(phase, model: model) }
            else if phase == .active { startup.retryWhenPossible() }
        }
        .onChange(of: startup.services != nil) {
            if let model = startup.services?.model { lifecycle.update(scenePhase, model: model) }
        }
        .onChange(of: startup.services?.model.account, initial: true) { _, account in
            if let account { lifecycle.accountChanged(to: account) }
        }
        .onChange(of: onboardingCompleted) { resumeRecording() }
    }

    private func resumeRecording() {
        guard let model = startup.services?.model else { return }
        Task { await model.resumeRecordingIfNeeded() }
    }
}

/// 記録と再生を支えるサービスは、保存済みのストアを開けたときにだけ始める。
@MainActor @Observable
final class ApplicationStartup {
    static let shared = ApplicationStartup()

    struct Services {
        let container: ModelContainer
        let model: AppModel
    }

    private(set) var services: Services?
    private(set) var isOpening = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var retryAfterOpening = false
    private init() {
        // バックグラウンド起動でもすぐ着手し、ストアを開く処理はメインスレッドを空けて行う。
        retry()
    }

    func retry() {
        guard services == nil, opening == nil else { return }
        isOpening = true
        let worker = Task.detached(priority: .userInitiated) { Result { try Self.openStore() } }
        opening = Task {
            finish(await worker.value)
            opening = nil
            if retryAfterOpening {
                retryAfterOpening = false
                retry()
            }
        }
    }

    func retryWhenPossible() {
        // ロック解除がオープン中に届いた場合も、失敗したらもう一度開く。
        if opening != nil { retryAfterOpening = true }
        else { retry() }
    }

    func waitUntilReady() async -> Services? {
        while let opening, !Task.isCancelled { await opening.value }
        return services
    }

    private nonisolated static func openStore() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
    }

    private func finish(_ result: Result<ModelContainer, any Error>) {
        isOpening = false
        switch result {
        case .failure(let error):
            let failure = error as NSError
            AppEventLog.record("storeOpenFailed", "\(failure.domain) \(failure.code)")
        case .success(let container):
            let model = AppModel(container: container)
            AppDelegate.onTerminate = { model.applicationWillTerminate() }
            MainThreadHangMonitor.start()
            PlaybackAudioSession.start()
            AutoPlay.shared.start()
            EnergyMetrics.shared.start()
            ListenTogether.shared.startListening()
            PlaceMemories.shared.start(container: container)
            WidgetBridge.configure(container: container)
            RecordStore.container = container
            SpotlightIndexer.reindex(onLaunch: true)
            services = Services(container: container, model: model)
        }
    }
}

/// アプリスイッチャーで上にスワイプして終了したとき（バックグラウンドで動いている間は willTerminate が呼ばれる）に、
/// 位置情報の取得とバックグラウンドの位置情報の表示（Dynamic Island）を止める
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static var onTerminate: (() -> Void)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// 「前にここで聴いた曲」の通知を押した・「再生」を選んだ: その曲をアプリの中で再生する
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == PlaceMemories.categoryID,
              let trackID = response.notification.request.content.userInfo["trackID"] as? String else { return }
        Task { @MainActor in
            _ = await ApplicationStartup.shared.waitUntilReady()
            try? await AppleMusicCatalog.shared.play(trackIDs: [trackID], from: 0)
        }
    }

    /// アプリを開いている間も、通知を出す
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated {
            Self.onTerminate?()
            AppEventLog.finishPendingWrites()
        }
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        MainActor.assumeIsolated { ApplicationStartup.shared.retryWhenPossible() }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        ArtworkCache.shared.discardDecodedImages()
        MainActor.assumeIsolated { MusicPageCache.shared.discardGenreCache() }
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }
}

/// 画面ごとの向き。地図・プレイヤー・履歴は横向きにもなるが、イントロは縦の作りなので縦に固定する
@MainActor
enum OrientationLock {
    private static var portraitLocks = 0

    static var mask: UIInterfaceOrientationMask { portraitLocks > 0 ? .portrait : .allButUpsideDown }

    /// 縦に固定する（横向きなら縦に回す）。画面が消えるときに unlock を呼ぶ
    static func lockPortrait() {
        portraitLocks += 1
        apply(.portrait)
    }

    static func unlock() {
        portraitLocks = max(0, portraitLocks - 1)
        if portraitLocks == 0 { apply(.allButUpsideDown) }
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}

extension View {
    /// この画面を出している間は縦に固定する
    func portraitLocked() -> some View {
        onAppear { OrientationLock.lockPortrait() }
            .onDisappear { OrientationLock.unlock() }
    }
}

extension EnvironmentValues {
    @Entry var reducesMotion = false
    /// 低電力モードでは動画アートワークを静止画にする。
    @Entry var isLowPowerMode = false
}

private struct MotionSettingsProvider: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    func body(content: Content) -> some View {
        content
            .environment(\.reducesMotion, reduceMotion)
            .environment(\.isLowPowerMode, lowPower)
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
            }
    }
}
