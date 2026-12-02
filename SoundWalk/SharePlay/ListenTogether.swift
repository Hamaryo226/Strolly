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
    // iOS 17 ではセッションから開始端末を判定できないため、開始ごとの ID を使う。
    var activationID: UUID?

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.title = "Strolly で一緒に聴く"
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
    var senderEpoch: UUID?
    var sequence: UInt64?

    var isValid: Bool {
        MusicLinks.isCatalogID(songID) && positionMs >= 0 && positionMs < Int.max / 2
            && sentAt.timeIntervalSinceReferenceDate.isFinite
    }

    func isNewer(than previous: Self) -> Bool {
        if let senderEpoch, senderEpoch == previous.senderEpoch, let sequence, let prior = previous.sequence {
            return sequence > prior
        }
        return sentAt > previous.sentAt
    }

    func position(at now: Date, duration: TimeInterval? = nil) -> TimeInterval {
        let elapsed = isPlaying ? now.timeIntervalSince(sentAt) : 0
        let position = max(0, Double(positionMs) / 1000 + elapsed)
        if let duration, duration.isFinite, duration > 0 { return min(position, duration) }
        return min(position, Double(Int.max) / 2000)
    }
}

@MainActor
@Observable
final class ListenTogether {
    static let shared = ListenTogether()

    /// SharePlay の最中か
    private(set) var isActive = false
    var isFollowing: Bool { isActive && !initiatesSession }
    private typealias Session = GroupSession<ListenTogetherActivity>
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var initiatesSession = false
    @ObservationIgnored private var pendingActivationID: UUID?
    @ObservationIgnored private var broadcastTask: Task<Void, Never>?
    @ObservationIgnored private var broadcastingTo: Set<Participant> = []
    @ObservationIgnored private var senderEpoch = UUID()
    @ObservationIgnored private var sequence: UInt64 = 0
    @ObservationIgnored private var latestReceived: ListenTogetherState?
    @ObservationIgnored private var application: (id: UUID, songID: String, task: Task<Void, Never>)?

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
        guard session == nil, !starting else { return nil }
        starting = true
        defer { starting = false }
        let id = UUID()
        let activity = ListenTogetherActivity(activationID: id)
        switch await activity.prepareForActivation() {
        case .activationPreferred:
            guard session == nil else { return nil }
            pendingActivationID = id
            do {
                let activated = try await activity.activate()
                if !activated, pendingActivationID == id { pendingActivationID = nil }
                return nil
            } catch {
                if pendingActivationID == id { pendingActivationID = nil }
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
        let previous = session
        reset()
        previous?.end()
    }

    private func configure(_ session: Session) {
        guard self.session?.id != session.id else { return }
        self.session?.leave()
        reset()
        self.session = session
        let initiates: Bool
        if #available(iOS 18.0, *) {
            initiates = session.isLocallyInitiated
        } else {
            initiates = pendingActivationID.map { $0 == session.activity.activationID } ?? false
        }
        if let pendingActivationID, pendingActivationID == session.activity.activationID {
            self.pendingActivationID = nil
        }
        initiatesSession = initiates
        let messenger = GroupSessionMessenger(session: session, deliveryMode: .reliable)
        tasks.append(Task {
            for await _ in session.$state.values {
                guard isCurrent(session) else { return }
                let state = session.state
                if case .invalidated = state {
                    reset()
                    return
                }
                isActive = state == .joined
                if initiates { updateBroadcasting(in: session, messenger: messenger) }
            }
        })
        if initiates {
            tasks.append(Task {
                for await _ in session.$activeParticipants.values {
                    guard isCurrent(session) else { return }
                    updateBroadcasting(in: session, messenger: messenger)
                }
            })
        } else {
            receive(in: session, messenger: messenger)
        }
        session.join()
        AppEventLog.record("sharePlay", initiates ? "host" : "join")
    }

    private func isCurrent(_ session: Session) -> Bool {
        !Task.isCancelled && self.session?.id == session.id
    }

    private func receive(in session: Session, messenger: GroupSessionMessenger) {
        tasks.append(Task {
            for await (state, _) in messenger.messages(of: ListenTogetherState.self) {
                guard isCurrent(session) else { return }
                guard session.state == .joined, state.isValid,
                      latestReceived.map({ state.isNewer(than: $0) }) ?? true else { continue }
                isActive = true
                latestReceived = state
                scheduleApplication(for: state.songID, in: session)
            }
        })
    }

    private func scheduleApplication(for songID: String, in session: Session) {
        // 同じ曲の更新は最新の状態にまとめ、曲が変われば前の曲の取得をキャンセルする。
        guard application?.songID != songID else { return }
        application?.task.cancel()
        let id = UUID()
        let task = Task {
            defer { if application?.id == id { application = nil } }
            var lastApplied: ListenTogetherState?
            while let next = desiredState(for: songID, in: session), next != lastApplied {
                await apply(songID: songID, in: session)
                lastApplied = next
            }
        }
        application = (id, songID, task)
    }

    private func reset() {
        application?.task.cancel()
        application = nil
        broadcastTask?.cancel()
        broadcastTask = nil
        broadcastingTo = []
        tasks.forEach { $0.cancel() }
        tasks = []
        session = nil
        latestReceived = nil
        senderEpoch = UUID()
        sequence = 0
        isActive = false
        initiatesSession = false
    }

    /// 相手がいる間だけ再生状態を確認し、参加者が増えたら次の周期を待たずに送る。
    private func updateBroadcasting(in session: Session, messenger: GroupSessionMessenger) {
        let peers = session.state == .joined ? session.activeParticipants.subtracting([session.localParticipant]) : []
        guard broadcastingTo != peers else { return }
        broadcastTask?.cancel()
        broadcastTask = nil
        broadcastingTo = peers
        guard !peers.isEmpty else { return }
        broadcastTask = Task {
            var lastSent: (state: ListenTogetherState, at: ContinuousClock.Instant)?
            while isCurrent(session), session.state == .joined {
                if var state = currentState(), shouldSend(state, after: lastSent) {
                    sequence &+= 1
                    state.senderEpoch = senderEpoch
                    state.sequence = sequence
                    do {
                        try await messenger.send(state, to: .only(peers))
                        lastSent = (state, .now)
                    } catch {
                        // 次の確認で現在の状態を送る。
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
    }

    private func shouldSend(_ state: ListenTogetherState,
                            after lastSent: (state: ListenTogetherState, at: ContinuousClock.Instant)?) -> Bool {
        guard let lastSent, lastSent.state.songID == state.songID, lastSent.state.isPlaying == state.isPlaying,
              lastSent.at.duration(to: .now) < .seconds(10) else { return true }
        return abs(lastSent.state.position(at: state.sentAt) - Double(state.positionMs) / 1000) >= 1.5
    }

    private func currentState() -> ListenTogetherState? {
        guard !PhotoVideoPreview.isActive else { return nil }
        let player = AppleMusicPlayback.shared
        guard let sample = player.synchronize(position: .exact),
              let song = player.queue.currentEntry?.soundWalkSong, MusicLinks.isCatalogID(song.id.rawValue) else {
            return nil
        }
        let seconds = sample.seconds
        let position = seconds.isFinite && seconds >= 0 && seconds < Double(Int.max) / 2000 ? Int(seconds * 1000) : 0
        return ListenTogetherState(songID: song.id.rawValue, positionMs: position,
                                   isPlaying: sample.isPlaying, sentAt: sample.at)
    }

    private func desiredState(for songID: String, in session: Session) -> ListenTogetherState? {
        guard isCurrent(session), session.state == .joined, let latestReceived, latestReceived.songID == songID else { return nil }
        return latestReceived
    }

    /// 曲を取得している間も次の指示を受け付け、終了したセッションや古い曲の準備で再生を変えない。
    private func apply(songID: String, in session: Session) async {
        guard desiredState(for: songID, in: session) != nil else { return }
        let player = AppleMusicPlayback.shared
        if player.queue.currentEntry?.soundWalkSong?.id.rawValue != songID {
            let catalog = AppleMusicCatalog.shared
            guard let song = try? await catalog.song(id: songID) else { return }
            try? await catalog.playInApp(ApplicationMusicPlayer.Queue(for: [song]), shuffle: nil, sharedStart: {
                guard let state = self.desiredState(for: songID, in: session) else { return nil }
                return (state.position(at: .now, duration: song.duration), state.isPlaying)
            })
            return
        }
        await player.endPreview()
        guard let state = desiredState(for: songID, in: session),
              let current = player.queue.currentEntry?.soundWalkSong, current.id.rawValue == songID else { return }
        let target = state.position(at: .now, duration: current.duration)
        let currentTime = player.playbackTime
        if !currentTime.isFinite || abs(currentTime - target) > 2 { player.playbackTime = target }
        let playing = player.state.playbackStatus == .playing
        if state.isPlaying && !playing {
            try? await player.play()
        } else if !state.isPlaying && playing {
            player.pause()
        }
    }
}
