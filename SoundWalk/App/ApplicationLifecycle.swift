import MediaPlayer
import SwiftUI

/// 記録・再生・ライブラリはアプリ全体で共有するため、全ウィンドウをまとめた状態で更新する。
@MainActor
final class ApplicationLifecycle {
    static let rebuildAfter: Duration = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--reload-after"), index + 1 < arguments.count,
           let seconds = Double(arguments[index + 1]), seconds >= 0, seconds < Double(Int64.max) / 2 {
            return .seconds(seconds)
        }
        #endif
        return .seconds(10 * 60)
    }()

    private enum AccountRefresh { case authorization, full }
    private var phase: ScenePhase?
    private var hasBeenActive = false
    private var backgroundAt: ContinuousClock.Instant?
    private var lastSleepCapture: ContinuousClock.Instant?
    private var foregroundTask: Task<Void, Never>?
    private var libraryObserver: Task<Void, Never>?
    private var refreshPlayback = false
    private var reloadTrail = false
    private var accountRefresh: AccountRefresh?

    func update(_ newPhase: ScenePhase, model: AppModel) {
        guard phase != newPhase else { return }
        let previous = phase
        phase = newPhase
        model.setArtworkRepairActive(newPhase == .active)
        // 起動中は最初のシーンが表示される前にも .background が届く。
        // 直前に操作していた画面や再生位置がないため、退避や MusicKit のキュー照合は不要。
        guard hasBeenActive || newPhase == .active else { return }
        let playback = AppleMusicPlayback.shared
        if newPhase != .active {
            MusicLibrarySync.shared.setActive(false, returningFromBackground: false)
            foregroundTask?.cancel()
            foregroundTask = nil
            if previous == .active {
                model.coordinator.appNoLongerActive()
                playback.rememberPlaybackBeforeSleep()
                lastSleepCapture = .now
            }
            if newPhase == .background, backgroundAt == nil {
                backgroundAt = .now
                AppEventLog.enteringBackground()
                model.coordinator.flushWhenBackgrounding()
                // ロック直前に読んだ値で足りる場合、続けて MusicKit を読み直さない。
                if lastSleepCapture.map({ $0.duration(to: .now) >= .seconds(1) }) != false {
                    playback.synchronize()
                }
            }
            return
        }

        let returned = backgroundAt != nil
        if returned, let backgroundAt {
            let longReturn = backgroundAt.duration(to: .now) >= Self.rebuildAfter
            refreshPlayback = true
            reloadTrail = reloadTrail || longReturn
            if longReturn { accountRefresh = .full }
            else if accountRefresh == nil { accountRefresh = .authorization }
        }
        hasBeenActive = true
        backgroundAt = nil
        lastSleepCapture = nil
        AppEventLog.record("foreground")
        MusicLibrarySync.shared.setActive(true, returningFromBackground: returned)
        playback.recoverAfterSleep(wasInBackground: returned)
        SpotlightIndexer.refreshIfNeeded()

        foregroundTask = Task(priority: .utility) { [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            let refreshPlayback = self.refreshPlayback
            let reloadTrail = self.reloadTrail
            self.refreshPlayback = false
            self.reloadTrail = false
            model.coordinator.appBecameActive(refreshPlayback: refreshPlayback, reloadTrail: reloadTrail)
            WidgetBridge.refreshCountsIfNeeded()
            MusicPageCache.shared.prepareHome(retryIfUnavailable: refreshPlayback)
            model.refreshMotionAuthorization()
            PlaceMemories.shared.refresh()
            await model.resumeRecordingIfNeeded()
            guard !Task.isCancelled, let refresh = self.accountRefresh else { return }
            self.accountRefresh = nil
            await model.refreshAccount(onlyIfAuthorizationChanged: refresh == .authorization)
        }
    }

    func accountChanged(to account: AppModel.AccountState) {
        guard account == .ready else {
            libraryObserver?.cancel()
            libraryObserver = nil
            MusicLibrarySync.shared.favoriteRatings.invalidate()
            return
        }
        if phase == .active { MusicPageCache.shared.prepareHome() }
        guard libraryObserver == nil, MPMediaLibrary.authorizationStatus() == .authorized else { return }
        libraryObserver = Task {
            guard !Task.isCancelled else { return }
            let library = MPMediaLibrary.default()
            let changes = NotificationCenter.default.notifications(named: .MPMediaLibraryDidChange)
            library.beginGeneratingLibraryChangeNotifications()
            defer { library.endGeneratingLibraryChangeNotifications() }
            for await _ in changes {
                guard !Task.isCancelled else { return }
                MusicLibrarySync.shared.libraryDidChange()
            }
        }
    }
}
