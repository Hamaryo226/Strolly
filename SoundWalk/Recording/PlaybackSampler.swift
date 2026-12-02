import Dispatch
import SoundWalkCore

/// 記録中は一つのタイマーで定期取得と再生操作後の取得を行う。
@MainActor
final class PlaybackSampler {
    private var timer: DispatchSourceTimer?
    private var generation: UInt64 = 0
    private var periodic: DispatchTime = .distantFuture
    private var requested: DispatchTime?
    private var scheduled: DispatchTime = .distantFuture

    func start(source: any MusicSource, onSnapshot: @escaping @MainActor @Sendable (PlaybackSnapshot) -> Void) {
        stop()
        let generation = self.generation
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.sample(generation: generation, source: source, onSnapshot: onSnapshot)
            }
        }
        self.timer = timer
        periodic = .now()
        schedule()
        timer.activate()
    }

    func refresh(after delay: DispatchTimeInterval = .nanoseconds(0)) {
        guard timer != nil else { return }
        let now = DispatchTime.now()
        if let requested, requested <= now { return }
        requested = now + delay
        schedule()
    }

    func stop() {
        generation &+= 1
        timer?.cancel()
        timer = nil
        requested = nil
        scheduled = .distantFuture
        periodic = .distantFuture
    }

    private func schedule() {
        // 操作が続いても、もともとの定期取得は後ろへずらさない。
        let deadline = min(periodic, requested ?? .distantFuture)
        guard scheduled != deadline else { return }
        scheduled = deadline
        timer?.schedule(deadline: deadline, leeway: .milliseconds(10))
    }

    private func sample(generation: UInt64, source: any MusicSource,
                        onSnapshot: @MainActor (PlaybackSnapshot) -> Void) {
        guard self.generation == generation else { return }
        let now = DispatchTime.now()
        let deadline = scheduled
        scheduled = .distantFuture
        guard now >= deadline else { schedule(); return }
        if let requested, requested <= now { self.requested = nil }
        onSnapshot(source.snapshot())
        guard self.generation == generation else { return }
        periodic = .now() + source.interval
        schedule()
    }
}
