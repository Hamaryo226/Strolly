import Combine
import Foundation
import MusicKit
import Observation
import SoundWalkCore

/// SoundWalk専用のApplicationMusicPlayer。実際のキューを読み、表示と操作に共有する。
/// 通常の再生キューは履歴への反映を有効にする。
@MainActor
final class AppleMusicPlayback {
    static let shared = AppleMusicPlayback()
    typealias Entry = MusicKit.MusicPlayer.Queue.Entry
    typealias Position = MusicKit.MusicPlayer.Queue.EntryInsertionPosition

    @MainActor @Observable final class Queue {
        @ObservationIgnored let changes = PassthroughSubject<Void, Never>()
        @ObservationIgnored weak var owner: AppleMusicPlayback?
        @ObservationIgnored private var cachedMediaIDs: Set<String>?
        private(set) var entries: [Entry] = []
        private(set) var currentEntry: Entry?
        private(set) var currentSongID: String?
        private(set) var isComplete = false
        private(set) var displayRevision: UInt64 = 0
        fileprivate(set) var recoverable: PlaybackResumeCheckpoint?
        var isReadable: Bool { currentEntry == nil ? !entries.isEmpty : readableIndex != nil }

        fileprivate var readableIndex: Int? {
            guard let currentEntry else { return nil }
            if let index = owner?.currentIndex, entries.indices.contains(index), entries[index].id == currentEntry.id {
                return index
            }
            return entries.firstIndex { $0.id == currentEntry.id }
        }

        var mediaIDs: Set<String> {
            if let cachedMediaIDs { return cachedMediaIDs }
            let ids = Set(entries.lazy.compactMap { PlayNextOrder.itemID($0) })
            cachedMediaIDs = ids
            return ids
        }

        func insert<S: Sequence, Item: PlayableMusicItem>(_ items: S, position: Position) async throws where S.Element == Item {
            guard let owner else { return }
            try await owner.insert(items.map { Entry($0) }, position: position)
        }
        fileprivate func update(entries: [Entry], current: Entry?, complete: Bool) {
            let entriesChanged = self.entries != entries
            guard entriesChanged || currentEntry != current || isComplete != complete else { return }
            if entriesChanged {
                self.entries = entries
                cachedMediaIDs = nil
            }
            currentEntry = current
            let songID = current?.soundWalkSong?.id.rawValue
            if currentSongID != songID { currentSongID = songID }
            isComplete = complete
            displayRevision &+= 1
            changes.send(())
        }
    }

    let queue = Queue()
    private(set) var revision: UInt64 = 0
    private var session: UInt64 = 0
    var queueSession: UInt64 { session }
    private var libraryTrackIDs: Set<String> = []
    func isLibraryTrack(id: String) -> Bool { libraryTrackIDs.contains(id) }
    private var native: ApplicationMusicPlayer { .shared }
    var state: MusicKit.MusicPlayer.State { native.state }
    let transportFeedback = PlaybackTransportFeedback()
    var displayIsPlaying: Bool { transportFeedback.observed ?? false }
    var playbackTime: TimeInterval {
        get { native.playbackTime }
        set {
            cancelWakeRecovery()
            seekNative(to: newValue)
        }
    }
    private var queueObserver: AnyCancellable?
    private var observedQueue: MusicKit.MusicPlayer.Queue?
    private let nativeQueueChanges = NativeQueueChanges()
    var nativeQueueVersion: UInt64 { nativeQueueChanges.version }
    private var observedQueueVersion: UInt64 = 0
    private var lastQueueRefresh: ContinuousClock.Instant?
    private var lastNativeEntry: Entry?
    private var positionCache = PlaybackPositionCache()
    private var known: [Entry] = []
    private var currentIndex: Int?
    private var expectedIndex: Int?
    private var awaitingStart = false
    private var complete = false
    private var previewSuspended = false
    private var historyEntry: (entryID: String, songID: MusicItemID)?
    private var mutation: Task<Void, Error>?
    private var mutationID: UUID?
    private var positionBeforeSleep: PlaybackWakeRecovery.Position?
    private var sleepInterruption = PlaybackWakeRecovery.Interruption.unknown
    private var wakeRecovery: Task<Void, Never>?
    private var explicitPauseAt: ContinuousClock.Instant?
    private var resumeStorage = PlaybackResumeStorage()
    private var checkpoint: PlaybackResumeCheckpoint? { resumeStorage.checkpoint }
    private var resumeTrack: (entryID: String, track: TrackInfo)?
    private var resumeOrder: (entryIndex: Int, songID: String, ids: [String], songIndex: Int)?
    private let resumeDisplayID = UUID()
    private var pendingRestoration: (session: UInt64, checkpoint: PlaybackResumeCheckpoint)?

    var recoverableNowPlaying: NowPlaying? {
        queue.recoverable.map { NowPlaying(playID: resumeDisplayID, track: $0.track, isPlaying: false, isEligible: false) }
    }

    init() { queue.owner = self }

    /// ロックの直前に鳴っていたキュー項目と再生位置を覚える。
    func rememberPlaybackBeforeSleep() {
        cancelWakeRecovery()
        sleepInterruption = .unknown
        let sample = synchronize(savePosition: true, forceQueueRefresh: true)
        guard canRecoverAfterSleep, state.playbackStatus == .playing else { return }
        // 一時停止直後にロックしたとき、更新前の再生状態を覚えない。
        if let explicitPauseAt, explicitPauseAt.duration(to: .now) < .seconds(1) { return }
        explicitPauseAt = nil
        positionBeforeSleep = wakePosition(using: sample)
    }

    func noteSleepInterruption(_ interruption: PlaybackWakeRecovery.Interruption) {
        guard positionBeforeSleep != nil else { return }
        sleepInterruption = interruption
    }

    func recoverAfterSleep(wasInBackground: Bool) {
        positionCache.clear()
        guard wasInBackground, positionBeforeSleep != nil else { cancelWakeRecovery(); return }
        wakeRecovery = Task {
            // 復帰と同時に届く割り込み通知と MusicKit の状態更新を待つ。
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard let before = positionBeforeSleep else { return }
            positionBeforeSleep = nil
            guard shouldRecoverPlayback(from: before) else { return }
            await PlaybackAudioSession.configure()
            guard shouldRecoverPlayback(from: before) else { return }
            enableListeningHistory()
            do {
                do {
                    try await native.play()
                } catch where AppleMusicError.isCancellation(error) {
                    try await Task.sleep(for: .milliseconds(300))
                    guard shouldRecoverPlayback(from: before) else { return }
                    try await native.play()
                }
                // play() の完了を待つ間に押された一時停止を優先する。
                if Task.isCancelled, explicitPauseAt != nil, canRecoverAfterSleep, wakePosition()?.matches(before) == true {
                    native.pause()
                }
                synchronize()
                AppEventLog.record("musicWakeRecovery", "status=\(state.playbackStatus)")
            } catch {
                if !Task.isCancelled { AppEventLog.record("musicWakeRecovery", "failed") }
            }
        }
    }

    private func shouldRecoverPlayback(from before: PlaybackWakeRecovery.Position) -> Bool {
        guard !Task.isCancelled, canRecoverAfterSleep, explicitPauseAt == nil, let current = wakePosition() else { return false }
        return PlaybackWakeRecovery.shouldResume(from: before, to: current, status: wakeStatus,
            duration: native.queue.currentEntry?.soundWalkSong?.duration, interruption: sleepInterruption)
    }

    private var canRecoverAfterSleep: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return false }
        #endif
        return MusicAuthorization.currentStatus == .authorized && !previewSuspended && !PhotoVideoPreview.isActive && !ListenTogether.shared.isActive
    }

    private func wakePosition() -> PlaybackWakeRecovery.Position? {
        wakePosition(using: synchronize(position: .exact))
    }

    private func wakePosition(using sample: PositionSample?) -> PlaybackWakeRecovery.Position? {
        guard let entry = native.queue.currentEntry else { return nil }
        let seconds = sample.flatMap { $0.entryID == entry.id ? $0.seconds : nil } ?? native.playbackTime
        return .init(session: session, entryID: entry.id, seconds: seconds)
    }

    private var wakeStatus: PlaybackWakeRecovery.Status {
        switch state.playbackStatus {
        case .playing: .playing
        case .paused: .paused
        case .stopped: .stopped
        case .interrupted: .interrupted
        default: .other
        }
    }

    private func cancelWakeRecovery() {
        positionBeforeSleep = nil
        wakeRecovery?.cancel()
        wakeRecovery = nil
    }

    typealias PositionSample = PlaybackPositionCache.Sample

    enum PositionSampling {
        case checkpoint
        case snapshot
        case exact
    }

    func positionForDisplay(entryID: String) -> PositionSample? {
        let version = nativeQueueChanges.version
        guard lastNativeEntry?.id == entryID, version == observedQueueVersion else { return nil }
        let status = state.playbackStatus
        // 一時停止中も状態は確認し、再生に戻ったらすぐ実測する。
        let maximumAge: Duration = status == .paused ? .seconds(2) : PlaybackPositionCache.reuseAge
        let sample = readPosition(entryID: entryID, queueVersion: version, status: status, maximumAge: maximumAge)
        // MusicKit から通知が来たら、以前の曲の表示に新しい再生位置を使わない。
        guard nativeQueueChanges.version == version else { return nil }
        transportFeedback.observe(playing: sample.isPlaying)
        return sample
    }

    private func readPosition(entryID: String?, queueVersion: UInt64, status: MusicPlayer.PlaybackStatus,
                              maximumAge: Duration) -> PositionSample {
        let context = PlaybackPositionCache.Context(entryID: entryID, session: session, queueVersion: queueVersion, status: status)
        return positionCache.read(context: context, queueIsSynchronized: queueVersion == observedQueueVersion, maximumAge: maximumAge) {
            self.native.playbackTime
        }
    }

    private func seekNative(to seconds: TimeInterval) {
        positionCache.clear()
        native.playbackTime = seconds
    }

    /// 現在の項目と曲順だけを揃える。位置の取得や保存は、記録・再生状態を読む側で行う。
    @discardableResult
    func synchronizeQueue(force: Bool = false) -> Bool {
        guard MusicAuthorization.currentStatus == .authorized else {
            transportFeedback.observe(playing: nil)
            positionCache.clear()
            if observedQueue != nil || !known.isEmpty || queue.currentEntry != nil {
                mutation?.cancel(); session &+= 1; revision &+= 1
                known = []; currentIndex = nil; expectedIndex = nil
                libraryTrackIDs = []
                awaitingStart = false; complete = false; previewSuspended = false
                queueObserver = nil; observedQueue = nil
                historyEntry = nil
                lastQueueRefresh = nil; lastNativeEntry = nil; resumeOrder = nil; resumeTrack = nil
                queue.update(entries: [], current: nil, complete: false)
            }
            queue.recoverable = nil
            return false
        }
        // 試聴も同じAppプレイヤーを使うので、試聴中は元のキューの表示を維持する。
        guard !previewSuspended else { return false }
        let nativeQueue = native.queue
        let sameQueue = observedQueue === nativeQueue
        observeQueue(nativeQueue)
        let version = nativeQueueChanges.version
        let current = nativeQueue.currentEntry
        let nativeEntries = nativeQueue.entries
        // 変更の通知や曲順の編集があれば全体を読み直す。並びに変化のない間は前回の結果を使う。
        // 通知だけでは見つからない変更も、10秒ごとの全体確認で取り込む。
        if force || !sameQueue || awaitingStart || !complete
            || version != observedQueueVersion || current != lastNativeEntry || known.count != nativeEntries.count {
            refreshQueue(entries: nativeEntries.playbackSnapshot, current: current, version: version)
        } else if lastQueueRefresh.map({ $0.duration(to: .now) >= .seconds(10) }) != false {
            let entries = nativeEntries.playbackSnapshot
            // 同じ配列を確認しただけなら、解決済みの表示項目と保存用の曲順を使い続ける。
            let hasResolvedCurrent = current == nil || currentIndex.map { index in
                entries.indices.contains(index) && entries[index].soundWalkSong != nil
            } == true
            if hasResolvedCurrent && entries.sharesPlaybackStorage(with: known) {
                lastQueueRefresh = .now
            } else {
                refreshQueue(entries: entries, current: current, version: version)
            }
        }
        return true
    }

    @discardableResult
    func synchronize(savePosition: Bool = false, position: PositionSampling = .checkpoint,
                     forceQueueRefresh: Bool = false) -> PositionSample? {
        guard synchronizeQueue(force: forceQueueRefresh) else { return nil }
        let current = lastNativeEntry
        let displayCurrent = queue.currentEntry
        let index = currentIndex
        let status = state.playbackStatus
        transportFeedback.observe(playing: status == .playing)
        let isIndependent = !PhotoVideoPreview.isActive && !ListenTogether.shared.isActive
        if isIndependent {
            if status == .playing, let current, let song = displayCurrent?.soundWalkSong {
                if historyEntry?.entryID != current.id || historyEntry?.songID != song.id {
                    historyEntry = (current.id, song.id)
                    MusicRecentHistory.shared.record(song)
                }
            } else if status == .stopped {
                historyEntry = nil
            }
        }
        let restoring = pendingRestoration?.session == session
        let canSave = index != nil && !awaitingStart && !restoring && status != .stopped && isIndependent
        let sample: PositionSample?
        if (position != .checkpoint || canSave), displayCurrent?.soundWalkSong != nil {
            // 復帰や保存の操作では実測し、表示と通常の記録では直前の実測を共有する。
            let age: Duration = (position == .exact || savePosition || forceQueueRefresh) ? .zero : PlaybackPositionCache.reuseAge
            sample = readPosition(entryID: current?.id, queueVersion: nativeQueueChanges.version, status: status,
                                  maximumAge: age)
        } else {
            sample = nil
        }
        if canSave, let current = displayCurrent, let index, let sample {
            saveCheckpoint(current: current, index: index, seconds: sample.seconds, force: savePosition || status == .paused)
        }
        let missing = current == nil && known.isEmpty && status != .playing && isIndependent
        let recoverable = (missing || restoring) ? checkpoint : nil
        if queue.recoverable != recoverable { queue.recoverable = recoverable }
        return sample
    }

    func followingEntries() -> ArraySlice<Entry> {
        guard let index = queue.readableIndex else { return [] }
        return queue.entries.dropFirst(index + 1)
    }

    func recommendationContext() -> RecommendationContinuation.Context? {
        guard synchronizeQueue() else { return nil }
        return observedRecommendationContext()
    }

    /// キュー通知の直後は、MusicKit を読み直さずに確定済みの表示状態を使う。
    func observedRecommendationContext() -> RecommendationContinuation.Context? {
        guard !previewSuspended, queue.isComplete, let current = queue.currentEntry,
              let index = queue.readableIndex else { return nil }
        return .init(session: queueSession, revision: revision, entryID: current.id,
                     queuedIDs: queue.mediaIDs, remaining: queue.entries.count - index - 1)
    }

    private func refreshQueue(entries: [Entry], current: Entry?, version: UInt64) {
        if !awaitingStart, !entries.hasSameEntryOrder(as: known) {
            revision &+= 1
        }
        known = entries
        let index = current.flatMap {
            PlaybackQueueCursor.index(of: $0.id, itemID: Self.itemID($0), in: entries,
                                      expected: expectedIndex, previous: currentIndex, starting: awaitingStart,
                                      entryID: { $0.id }, mediaID: Self.itemID)
        }
        currentIndex = index
        var displayCurrent = current
        if let index {
            // currentEntryの一時的な疎な情報で、解決済みのSongを上書きしない。
            if entries[index].soundWalkSong != nil { displayCurrent = entries[index] }
            expectedIndex = nil
            awaitingStart = false
        } else if current == nil, awaitingStart, let expectedIndex, entries.indices.contains(expectedIndex) {
            currentIndex = expectedIndex
            displayCurrent = entries[expectedIndex]
        }
        complete = true
        lastNativeEntry = current
        lastQueueRefresh = .now
        observedQueueVersion = version
        resumeOrder = nil
        resumeTrack = nil
        queue.update(entries: entries, current: displayCurrent, complete: true)
    }

    private var missingNativeQueue: Bool {
        guard !previewSuspended, !PhotoVideoPreview.isActive, !ListenTogether.shared.isActive else { return false }
        let nativeQueue = native.queue
        return nativeQueue.currentEntry == nil && nativeQueue.entries.isEmpty && state.playbackStatus != .playing
    }

    private func saveCheckpoint(current: Entry, index: Int, seconds: TimeInterval, force: Bool) {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2000 else { return }
        let track: TrackInfo
        if let resumeTrack, resumeTrack.entryID == current.id {
            track = resumeTrack.track
        } else {
            guard let song = current.soundWalkSong else { return }
            track = AppleMusicCatalog.checkpointTrackInfo(song)
            resumeTrack = (current.id, track)
        }
        guard let order = checkpointOrder(at: index, songID: track.id) else { return }
        resumeStorage.save(track: track, ids: order.ids, index: order.index, positionMs: Int(seconds * 1000),
                           libraryTrackIDs: libraryTrackIDs, force: force)
    }

    private func checkpointOrder(at entryIndex: Int, songID: String) -> (ids: [String], index: Int)? {
        guard known.indices.contains(entryIndex) else { return nil }
        if let resumeOrder, resumeOrder.entryIndex == entryIndex, resumeOrder.songID == songID {
            return (resumeOrder.ids, resumeOrder.songIndex)
        }
        var ids: [String] = []
        ids.reserveCapacity(known.count)
        var index = 0
        for (offset, entry) in known.enumerated() {
            if offset == entryIndex {
                // 一覧側の項目が未解決でも、再生中の項目から分かる曲をこの位置に入れる。
                index = ids.count
                ids.append(songID)
            } else if let id = entry.soundWalkSong?.id.rawValue {
                ids.append(id)
            }
        }
        if let checkpoint, checkpoint.ids == ids { ids = checkpoint.ids }
        resumeOrder = (entryIndex, songID, ids, index)
        return (ids, index)
    }

    /// 既存の Apple Music キューが読める間は、再生ボタンでもそのキューを優先する。
    func restoreMissingQueue(afterPlaybackFailure: Bool, isCurrent: () -> Bool) async throws -> (session: UInt64, checkpoint: PlaybackResumeCheckpoint)? {
        synchronize()
        guard isCurrent() else { throw CancellationError() }
        if let pendingRestoration, pendingRestoration.session == session, !missingNativeQueue { return pendingRestoration }
        guard let checkpoint, canRestore(checkpoint, afterPlaybackFailure: afterPlaybackFailure) else { return nil }
        let currentSession = session
        let songs = try await AppleMusicCatalog.shared.resolveResumeSongs(checkpoint: checkpoint) {
            isCurrent() && self.session == currentSession
        }
        try Task.checkCancellation()
        synchronize(forceQueueRefresh: true)
        guard isCurrent(), MusicAuthorization.currentStatus == .authorized, session == currentSession,
              self.checkpoint == checkpoint, canRestore(checkpoint, afterPlaybackFailure: afterPlaybackFailure) else { throw CancellationError() }
        guard let order = checkpoint.restoredOrder(available: Set(songs.keys)) else { throw AppleMusicError.notInCatalog }
        let entries = order.ids.compactMap { songs[$0].map { Entry($0) } }
        mutation?.cancel()
        session &+= 1
        libraryTrackIDs = checkpoint.libraryTrackIDs.intersection(songs.keys)
        pendingRestoration = (session, checkpoint)
        // 保存済みの実際の順番を再度シャッフルしない。
        state.shuffleMode = .off
        install(ApplicationMusicPlayer.Queue(entries, startingAt: entries[order.index]), complete: true)
        return (session, checkpoint)
    }

    private func canRestore(_ checkpoint: PlaybackResumeCheckpoint, afterPlaybackFailure: Bool) -> Bool {
        if missingNativeQueue { return true }
        guard afterPlaybackFailure, !PhotoVideoPreview.isActive, !ListenTogether.shared.isActive,
              state.playbackStatus == .paused || state.playbackStatus == .stopped,
              let currentIndex, queue.currentEntry?.soundWalkSong?.id.rawValue == checkpoint.track.id else { return false }
        guard let order = checkpointOrder(at: currentIndex, songID: checkpoint.track.id) else { return false }
        return order.ids == checkpoint.ids && order.index == checkpoint.index
    }

    func playRestoredQueue(session restoredSession: UInt64, checkpoint: PlaybackResumeCheckpoint, isCurrent: () -> Bool) async throws {
        try await prepareToPlay()
        try Task.checkCancellation()
        guard isCurrent(), session == restoredSession, !PhotoVideoPreview.isActive, !ListenTogether.shared.isActive else { throw CancellationError() }
        guard native.queue.currentEntry?.soundWalkSong?.id.rawValue == checkpoint.track.id else { throw AppleMusicError.notInCatalog }
        let durationMs = native.queue.currentEntry?.soundWalkSong?.duration.map { $0 * 1000 } ?? Double(checkpoint.track.durationMs)
        let savedMs = Double(checkpoint.positionMs)
        // 最後まで進んでいた曲は、再生ボタンで頭から再生する。
        seekNative(to: durationMs > 0 && savedMs >= durationMs - 1000 ? 0 : savedMs / 1000)
        try await play(isCurrent: isCurrent)
        guard isCurrent(), session == restoredSession else { return }
        pendingRestoration = nil
        synchronize(savePosition: true)
    }

    private func observeQueue(_ current: ApplicationMusicPlayer.Queue, adopting: Bool = false) {
        guard observedQueue !== current else { return }
        positionCache.clear()
        if observedQueue != nil && !adopting {
            session &+= 1; revision &+= 1; mutation?.cancel()
            libraryTrackIDs = []
        }
        observedQueue = current
        queueObserver = current.objectWillChange.sink { @Sendable [weak self, nativeQueueChanges] _ in
            guard nativeQueueChanges.markChanged() else { return }
            Task { @MainActor in
                nativeQueueChanges.beginRefresh()
                self?.synchronize()
            }
        }
    }

    /// 試聴終了時に元のAppキューを戻す。新しい再生指示が来ていたら触らない。
    func restorePreviewQueue(_ original: ApplicationMusicPlayer.Queue, expectedRevision: UInt64) -> Bool {
        guard previewSuspended, revision == expectedRevision else { return false }
        expectedIndex = original.currentEntry.flatMap { entry in original.entries.firstIndex { $0.id == entry.id } }
        native.queue = original
        awaitingStart = true
        previewSuspended = false
        observeQueue(native.queue, adopting: true)
        synchronize()
        return true
    }

    func releasePreviewReservation(expectedRevision: UInt64) {
        guard previewSuspended, revision == expectedRevision else { return }
        previewSuspended = false
        synchronize()
    }

    /// 明示的な再生・再開では、試聴を閉じてから通常の再生キューを操作する。
    func endPreview() async {
        await PhotoVideoPreview.active?.finish(resumeOriginal: false)
        synchronizeQueue()
        enableListeningHistory()
    }

    func replaceQueue(_ incoming: ApplicationMusicPlayer.Queue, libraryTrackIDs: Set<String>) {
        cancelWakeRecovery()
        explicitPauseAt = nil
        mutation?.cancel()
        session &+= 1
        self.libraryTrackIDs = libraryTrackIDs
        pendingRestoration = nil
        resumeStorage.clear()
        install(incoming, complete: true)
        AppEventLog.record("musicPlayback", "player=application queueHistory=requested")
    }

    private func install(_ incoming: ApplicationMusicPlayer.Queue, complete: Bool) {
        positionCache.clear()
        resumeTrack = nil
        previewSuspended = false
        revision &+= 1
        known = incoming.entries.playbackSnapshot
        expectedIndex = incoming.currentEntry.flatMap { entry in known.firstIndex { $0.id == entry.id } }
        currentIndex = nil
        awaitingStart = true
        self.complete = complete
        if #available(iOS 26.4, *) { incoming.affectsListeningHistory = true }
        native.queue = incoming
        enableListeningHistory()
        queue.update(entries: known, current: native.queue.currentEntry, complete: false)
        observeQueue(native.queue, adopting: true)
        synchronize()
    }

    private func enableListeningHistory() {
        if #available(iOS 26.4, *), !native.queue.affectsListeningHistory {
            native.queue.affectsListeningHistory = true
        }
    }

    func prepareToPlay() async throws {
        let requestedSession = session
        await PlaybackAudioSession.waitForConfiguration()
        try Task.checkCancellation()
        guard session == requestedSession, !previewSuspended else { throw CancellationError() }
        enableListeningHistory()
        try await native.prepareToPlay()
        synchronize()
    }
    func play(isCurrent: () -> Bool = { true }) async throws {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        cancelWakeRecovery()
        explicitPauseAt = nil
        let requestedSession = session
        await PlaybackAudioSession.waitForConfiguration()
        try Task.checkCancellation()
        guard session == requestedSession, explicitPauseAt == nil, !previewSuspended, isCurrent() else { throw CancellationError() }
        enableListeningHistory()
        try await native.play()
        positionCache.clear()
        synchronize()
    }
    @discardableResult
    func pause() -> PositionSample? {
        cancelWakeRecovery()
        explicitPauseAt = .now
        let sample = synchronize(savePosition: true)
        native.pause()
        transportFeedback.observe(playing: native.state.playbackStatus == .playing)
        positionCache.clear()
        return sample
    }
    func suspendForPreview() {
        cancelWakeRecovery()
        mutation?.cancel()
        revision &+= 1
        native.pause()
        positionCache.clear()
        previewSuspended = true
    }
    func skipToNextEntry() async throws {
        cancelWakeRecovery()
        revision &+= 1
        expectedIndex = currentIndex.map { $0 + 1 }
        try await native.skipToNextEntry()
        positionCache.clear()
        synchronize()
    }
    func skipToPreviousEntry() async throws {
        cancelWakeRecovery()
        revision &+= 1
        expectedIndex = currentIndex.map { max(0, $0 - 1) }
        try await native.skipToPreviousEntry()
        positionCache.clear()
        synchronize()
    }
    func select(_ entry: Entry) {
        cancelWakeRecovery()
        revision &+= 1
        expectedIndex = known.firstIndex { $0.id == entry.id }
        native.queue.currentEntry = entry
        synchronize(forceQueueRefresh: true)
    }

    private func serialize(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = mutation
        let context = session
        let id = UUID()
        let task = Task { @MainActor in
            _ = try? await previous?.value
            try Task.checkCancellation()
            guard context == session else { throw CancellationError() }
            synchronizeQueue(force: true)
            try await operation()
        }
        mutation = task
        mutationID = id
        defer { if mutationID == id { mutation = nil; mutationID = nil } }
        try await task.value
    }

    private func insert(_ entries: [Entry], position: Position) async throws {
        try await serialize { try await self.insertNative(entries, position: position) }
    }

    private func insertNative(_ entries: [Entry], position: Position, libraryIDs: Set<String> = []) async throws {
        let context = session
        try await native.queue.insert(entries, position: position)
        try Task.checkCancellation()
        guard context == session else { return }
        libraryTrackIDs.formUnion(libraryIDs)
        revision &+= 1
        if position == .afterCurrentEntry, let index = currentIndex {
            known.insert(contentsOf: entries, at: index + 1)
        } else if position == .afterCurrentEntry, let current = native.queue.currentEntry {
            known = [current] + entries
            currentIndex = 0
            complete = false
        } else {
            known.append(contentsOf: entries)
        }
        synchronize(forceQueueRefresh: true)
    }

    /// 追加の指示を直列に処理してから挿入位置を決める。連打でも「次に再生」の先入れ順を保つ。
    func enqueue(_ entries: [Entry], ids: [String], next: Bool, libraryIDs: Set<String>) async throws {
        try await serialize {
            let start = self.currentIndex.map { $0 + 1 } ?? 0
            let waiting = self.known.dropFirst(start).prefix {
                Self.itemID($0).map { PlayNextOrder.ids.contains($0) } ?? false
            }.count
            if self.native.queue.currentEntry == nil, self.complete {
                var updated = self.known
                updated.insert(contentsOf: entries, at: next ? waiting : updated.count)
                self.libraryTrackIDs.formUnion(libraryIDs)
                self.install(ApplicationMusicPlayer.Queue(updated), complete: true)
            } else if next, waiting > 0, self.queue.isComplete {
                try await self.insertPreservingPlayback(entries, at: start + waiting, libraryIDs: libraryIDs)
            } else {
                try await self.insertNative(entries, position: next ? .afterCurrentEntry : .tail, libraryIDs: libraryIDs)
            }
            if next {
                if waiting == 0 { PlayNextOrder.ids = Set(ids) }
                else { PlayNextOrder.ids.formUnion(ids) }
            }
        }
    }

    /// 選曲中に別のキューや手動編集へ変わっていないか、直列処理の内側でも確かめる。
    func appendRecommendations(_ entries: [Entry], expected: RecommendationContinuation.Context,
                               isAllowed: @escaping @MainActor () -> Bool = { true }) async throws -> Bool {
        var added = false
        try await serialize {
            guard !PhotoVideoPreview.isActive, self.queue.isComplete,
                  self.session == expected.session, self.revision == expected.revision,
                  let index = self.currentIndex, self.queue.entries.count - index - 1 == expected.remaining,
                  self.queue.currentEntry?.id == expected.entryID, self.queue.mediaIDs == expected.queuedIDs,
                  isAllowed() else { return }
            try await self.insertNative(entries, position: .tail)
            added = true
        }
        return added
    }

    /// 任意の位置への挿入は、把握している並びだけを使い、再生中の曲と位置を保って渡し直す。
    private func insertPreservingPlayback(_ entries: [Entry], at index: Int, libraryIDs: Set<String>) async throws {
        guard queue.isComplete, let current = native.queue.currentEntry else { return }
        let context = session
        let seconds = native.playbackTime
        let playing = native.state.playbackStatus == .playing
        var updated = known
        updated.insert(contentsOf: entries, at: min(max(index, 0), updated.count))
        libraryTrackIDs.formUnion(libraryIDs)
        install(ApplicationMusicPlayer.Queue(updated, startingAt: current), complete: true)
        let request = revision
        try await native.prepareToPlay()
        try Task.checkCancellation()
        guard revision == request, context == session else { return }
        if seconds.isFinite { seekNative(to: max(0, seconds)) }
        if playing { try await native.play() }
        synchronize()
    }

    private static func itemID(_ entry: Entry) -> String? {
        entry.item?.id.rawValue ?? entry.transientItem?.id.rawValue
    }
}

/// MusicKit の通知を受けた時点で、再生位置の観測から古い曲順を使わないようにする。
private final class NativeQueueChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var scheduled = false

    var version: UInt64 { lock.withLock { generation } }

    func markChanged() -> Bool {
        lock.withLock {
            generation &+= 1
            guard !scheduled else { return false }
            scheduled = true
            return true
        }
    }

    func beginRefresh() {
        lock.withLock { scheduled = false }
    }
}
