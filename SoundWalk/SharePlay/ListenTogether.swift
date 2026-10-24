import Foundation
import GroupActivities
import MusicKit
import Observation

/// SharePlay で一緒に聴く（FaceTime 中に、同じ曲を同じ位置で）。
///
/// MusicKit のアプリの中のプレイヤーには SharePlay で再生をそろえる仕組みがないので、自分でそろえる:
/// 始めた人（共有する人）が、今の曲・再生位置・再生中かを、曲が変わったとき・一時停止・シークのときと10秒ごとに送り、
/// ほかの人は受け取ったとおりに自分の Apple Music で鳴らす（それぞれに Apple Music のメンバーシップが要る）。
/// 2秒より大きくずれたら、位置を合わせ直す
struct ListenTogetherActivity: GroupActivity {
    static let activityIdentifier = "com.ryotahamaguchi.soundwalk.listen-together"

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.title = "Footnote で一緒に聴く"
        metadata.type = .listenTogether
        return metadata
    }
}

/// 共有する人が送る、今の再生の状態
struct ListenTogetherState: Codable, Equatable {
    let songID: String
    let positionMs: Int
    let isPlaying: Bool
    let sentAt: Date
}

@MainActor
@Observable
final class ListenTogether {
    static let shared = ListenTogether()

    /// SharePlay の最中か
    private(set) var isActive = false
    /// 自分が始めた（自分の再生をほかの人に合わせてもらう）か
    private(set) var isHost = false
    /// 一緒に聴いている人数（自分を含む）
    private(set) var participantCount = 0

    private var session: GroupSession<ListenTogetherActivity>?
    private var messenger: GroupSessionMessenger?
    private var tasks: [Task<Void, Never>] = []
    private var lastSent: ListenTogetherState?
    private var listening = false

    /// 起動したときに呼ぶ（FaceTime でほかの人が始めた SharePlay に入れるよう、待ち受ける）
    func startListening() {
        guard !listening else { return }
        listening = true
        Task {
            for await session in ListenTogetherActivity.sessions() {
                configure(session)
            }
        }
    }

    /// 自分の再生を、FaceTime の相手と一緒に聴く
    func start() async -> String? {
        let activity = ListenTogetherActivity()
        switch await activity.prepareForActivation() {
        case .activationPreferred:
            do {
                isHost = true
                _ = try await activity.activate()
                return nil
            } catch {
                isHost = false
                return "SharePlay を始められませんでした"
            }
        case .activationDisabled:
            return "FaceTime 中に使えます。通話を始めてからもう一度試してください"
        case .cancelled:
            return nil
        @unknown default:
            return nil
        }
    }

    func end() {
        session?.end()
        reset()
    }

    private func configure(_ session: GroupSession<ListenTogetherActivity>) {
        reset()
        self.session = session
        let messenger = GroupSessionMessenger(session: session)
        self.messenger = messenger
        tasks.append(Task {
            for await state in session.$state.values {
                if case .invalidated = state {
                    reset()
                    return
                }
                isActive = state == .joined
            }
        })
        tasks.append(Task {
            for await participants in session.$activeParticipants.values {
                participantCount = participants.count
                // あとから入った人にも、今の状態を送る
                if isHost { lastSent = nil; await broadcast() }
            }
        })
        tasks.append(Task {
            for await (state, _) in messenger.messages(of: ListenTogetherState.self) {
                guard !isHost else { continue }
                await apply(state)
            }
        })
        // 共有する人は、状態が変わったとき（2秒ごとに確かめる）と10秒ごとに送る
        tasks.append(Task {
            var lastPeriodic = Date.distantPast
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard isHost else { continue }
                let periodic = Date().timeIntervalSince(lastPeriodic) >= 10
                if periodic { lastPeriodic = Date(); lastSent = nil }
                await broadcast()
            }
        })
        session.join()
        AppEventLog.record("sharePlay", isHost ? "host" : "join")
    }

    private func reset() {
        tasks.forEach { $0.cancel() }
        tasks = []
        session = nil
        messenger = nil
        lastSent = nil
        isActive = false
        isHost = false
        participantCount = 0
    }

    /// 今の再生の状態を送る（前に送ったものから曲・再生中か・位置の進み方が変わったときだけ）
    private func broadcast() async {
        guard let messenger, let state = currentState() else { return }
        if let lastSent, lastSent.songID == state.songID, lastSent.isPlaying == state.isPlaying {
            let expected = lastSent.positionMs
                + (lastSent.isPlaying ? Int(state.sentAt.timeIntervalSince(lastSent.sentAt) * 1000) : 0)
            if abs(expected - state.positionMs) < 1500 { return }
        }
        lastSent = state
        try? await messenger.send(state)
    }

    private func currentState() -> ListenTogetherState? {
        let player = ApplicationMusicPlayer.shared
        guard case .song(let song)? = player.queue.currentEntry?.item, MusicLinks.isCatalogID(song.id.rawValue) else {
            return nil
        }
        let seconds = player.playbackTime
        return ListenTogetherState(songID: song.id.rawValue, positionMs: seconds.isFinite ? Int(seconds * 1000) : 0,
                                   isPlaying: player.state.playbackStatus == .playing, sentAt: Date())
    }

    /// 受け取った状態に合わせる（曲が違えば鳴らし直し、2秒より大きくずれていれば位置を合わせる）
    private func apply(_ state: ListenTogetherState) async {
        let player = ApplicationMusicPlayer.shared
        let target = state.positionMs + (state.isPlaying ? Int(Date().timeIntervalSince(state.sentAt) * 1000) : 0)
        let current: String?
        if case .song(let song)? = player.queue.currentEntry?.item { current = song.id.rawValue } else { current = nil }
        if current != state.songID {
            try? await AppleMusicCatalog.shared.play(trackIDs: [state.songID], from: 0)
            player.playbackTime = Double(target) / 1000
            if !state.isPlaying { player.pause() }
            return
        }
        let now = player.playbackTime.isFinite ? Int(player.playbackTime * 1000) : 0
        if abs(now - target) > 2000 { player.playbackTime = Double(target) / 1000 }
        let playing = player.state.playbackStatus == .playing
        if state.isPlaying && !playing {
            try? await player.play()
        } else if !state.isPlaying && playing {
            player.pause()
        }
    }
}
