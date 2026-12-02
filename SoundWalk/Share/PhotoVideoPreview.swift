import AVFoundation
import MusicKit
import Observation
import SoundWalkCore
import SwiftUI

/// 編集中の試聴。終わったら保存したキューと再生位置に戻す。
@MainActor @Observable
final class PhotoVideoPreview {
    private(set) static weak var active: PhotoVideoPreview?
    static var isActive: Bool { active != nil }

    private(set) var isPlaying = false
    private(set) var isPreparing = false
    private(set) var songPositionMs: Int?
    var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var audioPlayer: AVPlayer?
    @ObservationIgnored private var saved: SavedPlayback?
    @ObservationIgnored private var previewEntryIDs: [String] = []
    @ObservationIgnored private var previewQueue: ApplicationMusicPlayer.Queue?
    @ObservationIgnored private var localQueueCheck: (version: UInt64, validUntil: ContinuousClock.Instant)?
    @ObservationIgnored private var usesLocalAudio = false
    @ObservationIgnored private var mayResumeOriginal = true
    @ObservationIgnored private var sampledAt = ContinuousClock.now
    @ObservationIgnored private var clip: ShareVideoTiming.Clip?
    private var player: ApplicationMusicPlayer { .shared }

    private struct SavedPlayback {
        let revision: UInt64
        let wasAuthorized: Bool
        let queue: ApplicationMusicPlayer.Queue
        let localEntryIDs: [String]?
        let entry: MusicKit.MusicPlayer.Queue.Entry?
        let shuffle: MusicKit.MusicPlayer.ShuffleMode?
        let repeatMode: MusicKit.MusicPlayer.RepeatMode?
        let entryID: String?
        let position: TimeInterval
        let wasPlaying: Bool
        let track: TrackInfo?
    }

    var isRunning: Bool { isPlaying || isPreparing || saved != nil }

    func position(fallbackMs: Int) -> Int {
        guard let songPositionMs, let clip else { return fallbackMs }
        guard isPlaying else { return songPositionMs }
        let elapsed = sampledAt.duration(to: .now).components
        let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        return min(clip.startMs + clip.durationMs, songPositionMs + Int(milliseconds))
    }

    /// 試聴中は元の曲を一時停止した状態として記録する。
    static func recordingSnapshot(at date: Date) -> PlaybackSnapshot? {
        guard let active, let saved = active.saved, saved.wasAuthorized == AppleMusicCatalog.isAuthorized,
              active.ownsQueue() else { return nil }
        return PlaybackSnapshot(observedAt: date, content: saved.track.map(PlaybackContent.track),
                                progressMs: Int(saved.position * 1000), isPlaying: false)
    }

    private func ownsQueue(checkAllEntries: Bool = false) -> Bool {
        guard let saved else { return false }
        let normal = AppleMusicPlayback.shared
        guard normal.revision == saved.revision, normal.queue.currentEntry?.id == saved.entryID else { return false }
        let currentQueue = player.queue
        let entries = currentQueue.entries
        if let ids = saved.localEntryIDs {
            guard currentQueue === saved.queue, entries.count == ids.count else { return false }
            if let entryID = saved.entryID {
                guard currentQueue.currentEntry?.id == entryID, player.state.playbackStatus != .playing else { return false }
            }
            let version = normal.nativeQueueVersion
            if !checkAllEntries, let localQueueCheck, localQueueCheck.version == version, .now < localQueueCheck.validUntil {
                return true
            }
            // 通知のほかに定期的に照合する。同じキューの中で起きた変更は、保存時の項目と比べる。
            localQueueCheck = nil
            guard saved.wasAuthorized == AppleMusicCatalog.isAuthorized,
                  entries.elementsEqual(ids, by: { $0.id == $1 }) else { return false }
            if saved.entryID != nil {
                let seconds = player.playbackTime
                if seconds.isFinite, abs(seconds - saved.position) > 0.75 { return false }
            }
            localQueueCheck = (version, .now + .seconds(1))
            return true
        }
        guard currentQueue === previewQueue, !checkAllEntries || AppleMusicCatalog.isAuthorized else { return false }
        // 読み込みに失敗して空になっても、自分の試聴キューなら元の並びを復元できる。
        return entries.isEmpty || entries.elementsEqual(previewEntryIDs, by: { $0.id == $1 })
    }

    func start(item: PhotoShareItem, clip: ShareVideoTiming.Clip, audioURL: URL?, audioOriginMs: Int) {
        guard task == nil else { return }
        guard Self.active == nil else {
            error = "ほかの試聴を停止してから再生してください。"
            return
        }
        error = nil
        isPreparing = true
        songPositionMs = clip.startMs
        self.clip = clip
        usesLocalAudio = audioURL != nil
        mayResumeOriginal = true
        Self.active = self
        task = Task {
            var resumeOriginal = true
            do {
                guard !ListenTogether.shared.isActive else {
                    throw PhotoVideoExporter.Failure.message("SharePlayを終了してから試聴してください。")
                }
                let song: Song?
                if audioURL == nil {
                    guard AppleMusicCatalog.isAuthorized, let id = item.song?.trackID else {
                        throw AppleMusicError.notAuthorized
                    }
                    song = try await AppleMusicCatalog.shared.song(id: id)
                    try Task.checkCancellation()
                    await AppleMusicCatalog.shared.refreshSubscription()
                    guard AppleMusicCatalog.shared.subscription?.canPlayCatalogContent != false else {
                        throw AppleMusicError.notSubscribed
                    }
                    await PlaybackAudioSession.waitForConfiguration()
                } else {
                    song = nil
                }
                try Task.checkCancellation()
                guard !ListenTogether.shared.isActive else {
                    throw PhotoVideoExporter.Failure.message("SharePlayを終了してから試聴してください。")
                }
                guard Self.active === self else { throw CancellationError() }
                let normal = AppleMusicPlayback.shared
                let sample = normal.synchronize(position: .exact)
                let authorized = AppleMusicCatalog.isAuthorized
                let seconds = authorized ? (sample?.seconds ?? normal.playbackTime) : 0
                let wasPlaying = authorized && (sample?.isPlaying ?? (normal.state.playbackStatus == .playing))
                let track = AppleMusicCatalog.shared.cachedTrackPreview()
                if authorized { normal.suspendForPreview() }
                let originalQueue = player.queue
                saved = SavedPlayback(revision: normal.revision, wasAuthorized: authorized, queue: originalQueue,
                                      localEntryIDs: audioURL == nil ? nil : originalQueue.entries.map(\.id),
                                      entry: normal.queue.currentEntry,
                                      shuffle: player.state.shuffleMode, repeatMode: player.state.repeatMode,
                                      entryID: normal.queue.currentEntry?.id, position: seconds.isFinite ? max(0, seconds) : 0,
                                      wasPlaying: wasPlaying, track: track)
                Self.active = self

                if let audioURL {
                    let asset = AVURLAsset(url: audioURL)
                    let duration = try await asset.load(.duration).seconds
                    guard duration.isFinite, duration > 0, duration < Double(Int.max / 1000),
                          let start = clip.audioStartMs(fileStartsAtSongMs: audioOriginMs,
                                                       fileDurationMs: Int((duration * 1000).rounded())) else {
                        throw PhotoVideoExporter.Failure.message("音源ファイルに選択した範囲が含まれていません。開始位置と長さを確認してください。")
                    }
                    let audioItem = AVPlayerItem(asset: asset)
                    audioItem.forwardPlaybackEndTime = CMTime(value: Int64(start + clip.durationMs), timescale: 1000)
                    let audio = AVPlayer(playerItem: audioItem)
                    audio.actionAtItemEnd = .pause
                    audio.allowsExternalPlayback = false
                    audio.preventsDisplaySleepDuringVideoPlayback = false
                    audioPlayer = audio
                    let seeked = await audio.seek(to: CMTime(value: Int64(start), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard seeked else { throw PhotoVideoExporter.Failure.message("試聴の開始位置へ移動できませんでした。") }
                    try Task.checkCancellation()
                    guard ownsQueue(checkAllEntries: true), !ListenTogether.shared.isActive else { throw CancellationError() }
                    try await PlaybackAudioSession.activate()
                    guard ownsQueue(checkAllEntries: true), !ListenTogether.shared.isActive else { throw CancellationError() }
                    audio.play()
                } else if let song {
                    let queue = ApplicationMusicPlayer.Queue(for: [song])
                    if #available(iOS 26.4, *) { queue.affectsListeningHistory = false }
                    player.queue = queue
                    let installedQueue = player.queue
                    previewQueue = installedQueue
                    previewEntryIDs = installedQueue.entries.map(\.id)
                    player.state.shuffleMode = .off
                    player.state.repeatMode = MusicKit.MusicPlayer.RepeatMode.none
                    try await player.prepareToPlay()
                    await PlaybackAudioSession.waitForConfiguration()
                    try Task.checkCancellation()
                    guard ownsQueue(checkAllEntries: true), !ListenTogether.shared.isActive else { throw CancellationError() }
                    player.playbackTime = Double(clip.startMs) / 1000
                    try await player.play()
                }
                try Task.checkCancellation()
                isPreparing = false
                let deadline = ContinuousClock.now + .milliseconds(clip.durationMs) + .seconds(60)
                while !Task.isCancelled, ownsQueue(), !ListenTogether.shared.isActive {
                    let seconds: Double
                    let playing: Bool
                    let paused: Bool
                    if let audio = audioPlayer {
                        if audio.currentItem?.status == .failed {
                            throw PhotoVideoExporter.Failure.message("音源ファイルを再生できませんでした。")
                        }
                        seconds = audio.currentTime().seconds + Double(audioOriginMs) / 1000
                        playing = audio.timeControlStatus == .playing
                        paused = audio.timeControlStatus == .paused
                    } else {
                        let state = player.state.playbackStatus
                        seconds = player.playbackTime
                        playing = state == .playing
                        paused = state == .paused || state == .interrupted || state == .stopped
                    }
                    if seconds.isFinite {
                        sampledAt = .now
                        songPositionMs = clip.songMs(atVideoSeconds: seconds - Double(clip.startMs) / 1000)
                    }
                    isPlaying = playing
                    if let position = songPositionMs, position >= clip.startMs + clip.durationMs { break }
                    if paused {
                        resumeOriginal = false
                        break
                    }
                    guard ContinuousClock.now < deadline else {
                        throw PhotoVideoExporter.Failure.message("試聴の読み込みが停止しました。もう一度お試しください。")
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch is CancellationError {
            } catch {
                self.error = AppleMusicError.message(for: error) ?? error.localizedDescription
            }
            isPlaying = false
            isPreparing = true
            audioPlayer?.pause()
            audioPlayer = nil
            // 中止されたTaskのキャンセルを、元の再生の復帰へ引き継がない。
            let restoration = Task { @MainActor in
                await restore(resume: resumeOriginal && mayResumeOriginal)
            }
            await restoration.value
            isPreparing = false
            task = nil
        }
    }

    func stop(resetPosition: Bool = false) {
        guard task != nil else {
            if resetPosition { songPositionMs = nil }
            return
        }
        if isPlaying, !resetPosition, let clip { songPositionMs = position(fallbackMs: clip.startMs) }
        if player.state.playbackStatus == .interrupted ||
            (AppleMusicCatalog.isAuthorized && AppleMusicPlayback.shared.state.playbackStatus == .interrupted) {
            mayResumeOriginal = false
        }
        task?.cancel()
        audioPlayer?.pause()
        if !usesLocalAudio, Self.active === self, ownsQueue(checkAllEntries: true) { player.pause() }
        isPlaying = false
        isPreparing = task != nil
        if resetPosition { songPositionMs = nil }
    }

    func finish(resumeOriginal: Bool = true) async {
        if !resumeOriginal { mayResumeOriginal = false }
        stop()
        if saved == nil {
            // まだ検索中なら、通信の終了を待たず通常再生へ戻す。検索後にもキャンセルを確認する。
            if Self.active === self { Self.active = nil }
            return
        }
        await task?.value
    }

    private func restore(resume: Bool) async {
        defer {
            if Self.active === self { Self.active = nil }
            previewQueue = nil
            previewEntryIDs = []
            localQueueCheck = nil
            AutoPlay.shared.resumeAfterPreview()
        }
        guard let saved else { return }
        let canRestore = ownsQueue(checkAllEntries: true)
        let normal = AppleMusicPlayback.shared
        if !usesLocalAudio, canRestore { player.pause() }
        self.saved = nil
        guard canRestore else {
            normal.releasePreviewReservation(expectedRevision: saved.revision)
            return
        }
        if usesLocalAudio {
            normal.releasePreviewReservation(expectedRevision: saved.revision)
        } else {
            saved.queue.currentEntry = saved.entry
            guard normal.restorePreviewQueue(saved.queue, expectedRevision: saved.revision) else { return }
        }
        player.state.shuffleMode = saved.shuffle
        player.state.repeatMode = saved.repeatMode
        guard saved.entryID != nil else { return }
        normal.playbackTime = saved.position
        guard resume, mayResumeOriginal, saved.wasPlaying else { return }
        let restorationSession = normal.queueSession
        do {
            try await normal.prepareToPlay()
            normal.synchronize()
            guard mayResumeOriginal, normal.queueSession == restorationSession,
                  normal.queue.currentEntry?.id == saved.entryID,
                  normal.state.playbackStatus != .playing else { return }
            normal.playbackTime = saved.position
            try await normal.play()
        } catch {
            self.error = "試聴は終了しましたが、元の曲を再開できませんでした。プレイヤーから再生してください。"
        }
    }

}

struct PhotoVideoPreviewCard: View {
    let video: PhotoVideoShare
    let item: PhotoShareItem
    let artwork: UIImage?
    let tint: Color
    let format: ShareCardFormat
    let background: UIImage
    let bright: Bool
    @State private var motion = PlayerArtworkPlayback(framePixelLimit: 180, preferredVideoResolution: 360)
    @State private var isVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLowPowerMode) private var lowPower
    @Environment(\.scenePhase) private var scenePhase

    private var animates: Bool { isVisible && scenePhase == .active && video.preview.isPlaying }
    private var showsLyrics: Bool { isVisible && video.showsLyrics && !video.lyricTimeline.lines.isEmpty }

    private var motionURL: URL? {
        animates && video.usesMotion && !reduceMotion && !lowPower ? video.motionURL : nil
    }

    var body: some View {
        if #available(iOS 18.0, *) {
            card.onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
        } else {
            card.onAppear { isVisible = true }
        }
    }

    private var card: some View {
        let motionURL = motionURL
        return GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animates || !showsLyrics)) { _ in
                PhotoShareCard(item: item, photo: nil, artwork: motion.motionFrame ?? artwork, tint: tint,
                               format: format, renderedBackground: background, brightForeground: bright,
                               lyric: showsLyrics ? PhotoVideoLyric.current(video.lyricTimeline,
                                        at: video.preview.position(fallbackMs: video.clip(for: item).startMs)) : nil)
                    .scaleEffect(geometry.size.width / format.size.width, anchor: .topLeading)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
        }
        .aspectRatio(format.size.width / format.size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
        .accessibilityIdentifier("photo.video.livePreview")
        .task(id: motionURL) {
            if let motionURL {
                motion.configure(trackID: item.photoID, videoURL: motionURL, isPlaying: true)
            } else {
                motion.stop()
            }
        }
        .onDisappear { motion.stop() }
    }
}

struct PhotoVideoPreviewControls: View {
    let video: PhotoVideoShare
    let item: PhotoShareItem

    var body: some View {
        HStack(spacing: 12) {
            Button { video.togglePreview(item: item) } label: {
                Group {
                    if video.preview.isPreparing {
                        ProgressView()
                    } else {
                        Image(systemName: video.preview.isRunning ? "stop.fill" : "play.fill")
                            .font(.headline)
                    }
                }
                .frame(width: 44, height: 44)
                .background(Color.pink.opacity(0.12), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.pink)
            .disabled(video.exporting || video.preparing || (item.song == nil && video.audioURL == nil))
            .accessibilityLabel(video.preview.isRunning ? "試聴を停止" : "選択範囲を試聴")
            .accessibilityIdentifier("photo.video.preview.play")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(video.preview.isRunning ? "試聴中" : "この範囲を試聴")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(video.audioURL == nil ? "Apple Music" : "追加した音源")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TimelineView(.animation(minimumInterval: 0.1, paused: !video.preview.isPlaying)) { _ in
                    let clip = video.clip(for: item)
                    let position = video.preview.position(fallbackMs: clip.startMs)
                    HStack(spacing: 8) {
                        Text(PhotoVideoOptions.time(Double(position) / 1000))
                        ProgressView(value: Double(max(0, position - clip.startMs)), total: Double(clip.durationMs))
                        Text(PhotoVideoOptions.time(Double(clip.startMs + clip.durationMs) / 1000))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("photo.video.preview.position")
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}
