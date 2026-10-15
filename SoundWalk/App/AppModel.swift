import Foundation
import Observation
import SwiftData

/// ログイン状態とRecordingCoordinatorを束ねる
@MainActor
@Observable
final class AppModel {
    enum AccountState: Equatable {
        case checking
        /// 自分の開発者アプリの Client ID が未入力
        case needsClientID
        case loggedOut
        case notPremium
        case ready(displayName: String?)
    }

    private(set) var account: AccountState = .checking
    private(set) var authError: String?
    let coordinator: RecordingCoordinator
    let locationPermission = LocationPermission()
    private(set) var isRoadMatchingEnabled = RoadMatchingSettings.isEnabled

    private let client: SpotifyAPIClient
    private let auth = SpotifyAuthService()
    private let processingQueue: ProcessingQueue

    init(container: ModelContainer) {
        let client = SpotifyAPIClient()
        self.client = client
        let queue = ProcessingQueue(context: container.mainContext)
        processingQueue = queue
        coordinator = RecordingCoordinator(context: container.mainContext,
                                           source: SpotifySource(client: client),
                                           processingQueue: queue,
                                           locationRecorder: LocationRecorder())
        // 前回の強制終了などで取り残された再生を片付ける
        queue.recoverLeftovers()
    }

    func refreshAccount() async {
        guard SpotifyConfig.hasClientID else {
            account = .needsClientID
            return
        }
        guard await client.isLoggedIn else {
            account = .loggedOut
            return
        }
        do {
            let user = try await client.currentUser()
            // product が返らない（Development Mode）場合は判定できないので通す
            account = user.isPremium == false ? .notPremium : .ready(displayName: user.displayName)
        } catch SpotifyAPIError.notAuthorized {
            account = .loggedOut
        } catch SpotifyAPIError.forbidden {
            // 開発者アプリの所有者と別のSpotifyアカウントでログインした
            authError = SpotifyAPIError.forbidden.localizedDescription
            await client.logout()
            account = .loggedOut
        } catch {
            // オフライン等。ログイン済みとして扱い、記録開始時に再確認される
            authError = error.localizedDescription
            account = .ready(displayName: nil)
        }
    }

    func login() async {
        authError = nil
        do {
            let tokens = try await auth.authorize()
            await client.setTokens(tokens)
            await refreshAccount()
        } catch SpotifyAuthError.cancelled {
            // 何もしない
        } catch {
            authError = error.localizedDescription
        }
    }

    func logout() async {
        coordinator.stop()
        await client.logout()
        account = SpotifyConfig.hasClientID ? .loggedOut : .needsClientID
    }

    /// Client ID を保存する。トークンは発行元の Client ID に紐づくので、変更時はログアウトする
    func saveClientID(_ value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard SpotifyConfig.isValidClientID(trimmed) else {
            authError = "Client IDは32桁の英数字（0〜9、a〜f）です"
            return
        }
        authError = nil
        if trimmed != SpotifyConfig.clientID {
            coordinator.stop()
            await client.logout()
            SpotifyConfig.clientID = trimmed
        }
        await refreshAccount()
    }

    enum StartBlocker: Equatable {
        case permissionPending
        case locationDenied
        case locationRestricted
        case reducedAccuracy
    }

    /// 位置情報の許可を確かめてから記録を始める。始められなければ理由を返す
    func startRecording(crossfade: TimeInterval) async -> StartBlocker? {
        let permission = locationPermission
        switch permission.state {
        case .notDetermined:
            // イントロを飛ばした場合など。確認を出して、答えが出るまで待つ
            permission.request()
            for _ in 0..<600 where permission.state == .notDetermined {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard permission.state != .notDetermined else { return .permissionPending }
            return await startRecording(crossfade: crossfade)
        case .denied:
            return .locationDenied
        case .restricted:
            return .locationRestricted
        case .reducedAccuracy:
            // この記録の間だけ正確な位置情報を使えるよう確認を出す
            guard await permission.requestTemporaryFullAccuracy() else { return .reducedAccuracy }
        case .ready:
            break
        }
        coordinator.start(crossfade: crossfade)
        return nil
    }

    /// ルートを道に沿って補正するか
    func setRoadMatching(_ enabled: Bool) {
        isRoadMatchingEnabled = enabled
        processingQueue.setRoadMatching(enabled: enabled)
    }

    /// 設定画面から Client ID を入れ直す
    func changeClientID() async {
        coordinator.stop()
        await client.logout()
        account = .needsClientID
    }
}
