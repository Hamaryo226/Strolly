import Foundation
import SoundWalkCore

/// 表示された行の問い合わせをまとめる。同じ曲が複数の行にあっても取得は一度だけ。
@MainActor
final class QueueArtworkRequests {
    private typealias Listener = CheckedContinuation<URL?, Never>

    private struct Request {
        let track: TrackInfo
        var listeners: [UUID: Listener] = [:]
    }

    private var pending: [String: Request] = [:]
    private var fetching: Set<String> = []
    private var worker: Task<Void, Never>?
    private let load: ([TrackInfo]) async -> [String: URL]

    init(load: @escaping ([TrackInfo]) async -> [String: URL]) {
        self.load = load
    }

    func artwork(for track: TrackInfo) async -> URL? {
        let listenerID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { listener in
                guard !Task.isCancelled else { listener.resume(returning: nil); return }
                pending[track.id, default: Request(track: track)].listeners[listenerID] = listener
                startIfNeeded()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(trackID: track.id, listenerID: listenerID) }
        }
    }

    private func startIfNeeded() {
        guard worker == nil, !pending.isEmpty else { return }
        worker = Task {
            // 同じ描画で複数行が出たとき、まとめてカタログに問い合わせる。
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch { return }
            while !pending.isEmpty {
                let tracks = pending.values.prefix(6).map(\.track)
                fetching = Set(tracks.map(\.id))
                let urls = await load(tracks)
                guard !Task.isCancelled else { return }
                for id in fetching {
                    let request = pending.removeValue(forKey: id)
                    request?.listeners.values.forEach { $0.resume(returning: urls[id]) }
                }
                fetching.removeAll()
            }
            worker = nil
        }
    }

    private func cancel(trackID: String, listenerID: UUID) {
        guard let listener = pending[trackID]?.listeners.removeValue(forKey: listenerID) else { return }
        listener.resume(returning: nil)
        guard pending[trackID]?.listeners.isEmpty == true else { return }
        if !fetching.contains(trackID) { pending[trackID] = nil }

        // 表示中の行が共有している要求はそのまま続ける。全員が離れたら次の行をすぐに読めるようにする。
        let abandonedBatch = !fetching.isEmpty && fetching.allSatisfy { pending[$0]?.listeners.isEmpty == true }
        if abandonedBatch {
            for id in fetching { pending[id] = nil }
            fetching.removeAll()
        }
        if abandonedBatch || pending.isEmpty {
            worker?.cancel()
            worker = nil
            startIfNeeded()
        }
    }
}
