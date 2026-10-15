import CoreLocation
import Foundation
import Observation
import SoundWalkCore
import SwiftData

/// 記録セッションの統括。位置情報と再生情報を受け取り、PlaybackTracker の判定結果を SwiftData に保存する。
///
/// 完走が確定した再生は `pending` で保存して ProcessingQueue に渡し、
/// 位置情報との突き合わせが終わったものから processed になる。
@MainActor
@Observable
final class RecordingCoordinator {
    private(set) var isRecording = false
    private(set) var nowPlaying: NowPlaying?
    private(set) var lastError: String?

    private let context: ModelContext
    private let source: any MusicSource
    private let processingQueue: ProcessingQueue
    private let locationRecorder: LocationRecorder
    private var tracker: PlaybackTracker?
    private var session: RecordingSession?
    private var locationTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?

    init(context: ModelContext, source: any MusicSource, processingQueue: ProcessingQueue,
         locationRecorder: LocationRecorder) {
        self.context = context
        self.source = source
        self.processingQueue = processingQueue
        self.locationRecorder = locationRecorder
    }

    func start(crossfade: TimeInterval) {
        guard !isRecording else { return }
        let now = Date()
        let session = RecordingSession(startedAt: now)
        context.insert(session)
        self.session = session
        tracker = PlaybackTracker(recordingStartedAt: now, config: TrackerConfig(crossfade: crossfade))
        isRecording = true
        lastError = nil

        let locations = locationRecorder.start()
        locationTask = Task { [weak self] in
            for await location in locations {
                self?.record(location)
            }
        }

        let snapshots = source.snapshots()
        playbackTask = Task { [weak self] in
            for await snapshot in snapshots {
                self?.handle(snapshot)
            }
            // ストリームが終わった＝再ログインが必要など
            if let self, self.isRecording {
                self.lastError = "再生情報を取得できなくなりました。Spotifyに再ログインしてください"
            }
        }
        save()
    }

    func stop() {
        guard isRecording else { return }
        playbackTask?.cancel()
        locationTask?.cancel()
        playbackTask = nil
        locationTask = nil
        locationRecorder.stop()

        let now = Date()
        if let events = tracker?.finish(at: now) { apply(events) }
        session?.endedAt = now
        if let sessionID = session?.id {
            processingQueue.flush(sessionID: sessionID)
        }
        tracker = nil
        session = nil
        nowPlaying = nil
        isRecording = false
        save()
    }

    // MARK: - 入力処理

    private func record(_ location: CLLocation) {
        guard let session else { return }
        let sample = LocationSample(
            sessionID: session.id,
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            speed: location.speed)
        sample.session = session
        context.insert(sample)
        // 位置は高頻度なので保存はスナップショット側のタイミングにまとめる（未保存でもfetchには含まれる）
        processingQueue.locationRecorded(at: location.timestamp, sessionID: session.id)
    }

    private func handle(_ snapshot: PlaybackSnapshot) {
        guard let session, tracker != nil else { return }
        let record = PlaybackSnapshotRecord(snapshot)
        record.session = session
        context.insert(record)

        let events = tracker?.ingest(snapshot) ?? []
        apply(events)
        nowPlaying = tracker?.nowPlaying
        save()
    }

    private func apply(_ events: [TrackerEvent]) {
        for event in events {
            switch event {
            case .started(let playID, let track, let eligible, let at):
                // 記録対象外（途中から始まっていた等）は保存しない
                guard eligible else { continue }
                let play = TrackPlayRecord(playID: playID, track: track, observedAt: at)
                play.session = session
                context.insert(play)

            case .completed(let completed):
                guard let play = fetchPlay(completed.playID) else { continue }
                play.runs = completed.runs
                play.startedAt = completed.startedAt
                play.endedAt = completed.endedAt
                play.status = .pending
                processingQueue.enqueue(playID: completed.playID)

            case .discarded(let playID, _, let reason, _):
                guard let play = fetchPlay(playID) else { continue }
                play.status = .discarded
                play.discardReason = reason
            }
        }
    }

    private func fetchPlay(_ playID: UUID) -> TrackPlayRecord? {
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.playID == playID })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func save() {
        do {
            try context.save()
        } catch {
            lastError = "保存に失敗しました: \(error.localizedDescription)"
        }
    }
}
