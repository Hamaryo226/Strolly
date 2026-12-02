struct ReplayPlaybackClock {
    private var lastTick: ContinuousClock.Instant?

    mutating func reset() { lastTick = nil }

    /// 再開時の最初のフレームで基準だけを決め、非表示だった時間を加えない。
    mutating func elapsed(at tick: ContinuousClock.Instant) -> Double? {
        defer { lastTick = tick }
        guard let lastTick, tick > lastTick else { return nil }
        let duration = lastTick.duration(to: tick).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
}
