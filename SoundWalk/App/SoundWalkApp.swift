import SwiftData
import SwiftUI
import UIKit
import UserNotifications

@main
struct SoundWalkApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    private let container: ModelContainer
    @State private var model: AppModel

    init() {
        do {
            let container = try ModelContainer(for: Schema(PersistenceSchema.models))
            self.container = container
            let model = AppModel(container: container)
            _model = State(initialValue: model)
            AppDelegate.onTerminate = { model.applicationWillTerminate() }
            // 画面が固まったときの手がかりを、開発用のログに残す
            MainThreadHangMonitor.start()
            PlaybackAudioSession.start()
            // 次に流れる曲がなくなったら、おすすめの曲を続けて流す
            AutoPlay.shared.start()
            EnergyMetrics.shared.start()
            ListenTogether.shared.startListening()
            PlaceMemories.shared.start(container: container)
            WalkActivity.resume()
            // Siri・Spotlight から記録を読めるように
            RecordStore.container = container
            RecordStore.model = model
            SpotlightIndexer.reindex()
        } catch {
            fatalError("ModelContainer の作成に失敗: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .modifier(ReducesMotionProvider())
        }
        .modelContainer(container)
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
        await MainActor.run {
            Task { try? await AppleMusicCatalog.shared.play(trackIDs: [trackID], from: 0) }
        }
    }

    /// アプリを開いている間も、通知を出す
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated { Self.onTerminate?() }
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
    /// 動きを控えめにするか。視差効果を減らす設定に加えて、低電力モードの間も控えめにする（電池を持たせるため）。
    /// 画面ではこちらを見る（`accessibilityReduceMotion` を直接見ない）
    @Entry var reducesMotion = false
}

/// 視差効果を減らす設定と低電力モードを見て、`reducesMotion` を下の画面に渡す
private struct ReducesMotionProvider: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    func body(content: Content) -> some View {
        content
            .environment(\.reducesMotion, reduceMotion || lowPower)
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}
