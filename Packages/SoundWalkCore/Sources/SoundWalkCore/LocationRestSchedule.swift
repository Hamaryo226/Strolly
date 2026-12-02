/// 精度のよい地点を基準に、静止判定と静止中の位置記録の期限を決める。
public struct LocationRestSchedule: Sendable {
    public enum Action: Equatable, Sendable {
        case reduceAccuracy
        case repeatAnchor
    }

    private static let restAfter: Duration = .seconds(90)
    private static let anchorInterval: Duration = .seconds(30)

    private var anchorSince: ContinuousClock.Instant?
    private var movedAt: ContinuousClock.Instant?
    private var anchorDelivery: ContinuousClock.Instant?

    public init() {}

    public var isResting: Bool { anchorDelivery != nil }

    public var deadline: ContinuousClock.Instant? {
        if let anchorDelivery { return anchorDelivery }
        guard let anchorSince else { return nil }
        return max(anchorSince, movedAt ?? anchorSince).advanced(by: Self.restAfter)
    }

    public mutating func setAnchor(at time: ContinuousClock.Instant) {
        anchorSince = time
    }

    public mutating func observeMovement(at time: ContinuousClock.Instant) {
        movedAt = time
    }

    public mutating func leaveRest(at time: ContinuousClock.Instant) {
        guard isResting else { return }
        anchorDelivery = nil
        anchorSince = time
    }

    public mutating func action(at time: ContinuousClock.Instant) -> Action? {
        guard let deadline, time >= deadline else { return nil }
        let action: Action = isResting ? .repeatAnchor : .reduceAccuracy
        // スリープ中に通り過ぎた期限の分まで、同じ地点を遡って記録しない。
        anchorDelivery = time.advanced(by: Self.anchorInterval)
        return action
    }
}
