import ActivityKit
import Foundation

/// 曲を聴きながら歩いている間のライブアクティビティを始める・新しくする・終える（`WalkActivityAttributes`）。
/// ウィジェットと同じ値（`WidgetData`）を `WidgetBridge` から受け取る。
/// - アプリの中で再生を始めたときに始める（ライブアクティビティは、アプリが前に出ているときにしか始められない）
/// - 一時停止して10分たったら終える
/// - ロック画面で消されたら、次に再生を始めるまで出さない
/// - 設定でオフにできる（初期値はオン）
@MainActor
enum WalkActivity {
    typealias State = WalkActivityAttributes.ContentState

    enum Settings {
        static let key = "walkActivityEnabled"
        static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    }

    private static var activity: Activity<WalkActivityAttributes>?
    private static var sent: State?
    private static var wasPlaying: Bool?
    private static var artworkVersion = 0
    private static var endTask: Task<Void, Never>?
    private static let idleLimit: Duration = .seconds(10 * 60)

    /// 起動したとき。前に動いていたもの（アプリが終了しても残ることがある）を引き継ぐ
    static func resume() {
        activity = Activity<WalkActivityAttributes>.activities.first { $0.activityState == .active || $0.activityState == .stale }
    }

    static func update(_ data: WidgetData) {
        guard Settings.isEnabled else {
            end()
            return
        }
        let state = State(title: data.title, artist: data.artist, isPlaying: data.isPlaying, todaySongs: data.todaySongs,
                          todayMeters: data.todayMeters, artworkVersion: artworkVersion)
        let startedPlaying = data.isPlaying && wasPlaying != true
        wasPlaying = data.isPlaying

        if data.isPlaying {
            endTask?.cancel()
            endTask = nil
        } else {
            scheduleEnd()
        }

        guard let activity, activity.activityState == .active || activity.activityState == .stale else {
            // 動いていない（まだ始めていない・終えた・ロック画面で消された）。再生を始めたときだけ始める
            self.activity = nil
            guard startedPlaying, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            self.activity = try? Activity.request(attributes: WalkActivityAttributes(startedAt: Date()),
                                                  content: ActivityContent(state: state, staleDate: nil))
            sent = state
            return
        }
        guard state != sent else { return }
        sent = state
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// ジャケットの画像を書き直したとき（同じファイル名なので、描き直してもらう）
    static func artworkChanged() {
        artworkVersion += 1
        guard let activity, var state = sent else { return }
        state.artworkVersion = artworkVersion
        sent = state
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// 今出ているものを終える（設定でオフにしたとき・一時停止が続いたとき）
    static func end() {
        endTask?.cancel()
        endTask = nil
        guard let activity else { return }
        self.activity = nil
        sent = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private static func scheduleEnd() {
        guard endTask == nil, activity != nil else { return }
        endTask = Task {
            try? await Task.sleep(for: idleLimit)
            guard !Task.isCancelled else { return }
            endTask = nil
            end()
        }
    }
}
