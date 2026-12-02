import Foundation

/// iPhone が記録している動きの種類（CoreMotion の動きの判定）
public enum MotionActivity: String, Sendable, Codable, Equatable {
    case stationary, walking, running, cycling, automotive, unknown
}

/// 短い時間ごとの歩数と歩いた距離（歩数計）
public struct StepBucket: Sendable, Codable, Equatable {
    public var start: Date
    public var end: Date
    public var steps: Int
    /// 歩数計が見積もった歩いた距離（m）。見積もれない機種では nil（歩数から見積もる）
    public var distance: Double?

    public init(start: Date, end: Date, steps: Int, distance: Double? = nil) {
        self.start = start
        self.end = end
        self.steps = steps
        self.distance = distance
    }
}

/// 動きの種類が切り替わった時刻と、その後の種類（次の切り替わりまで続く）
public struct ActivitySpan: Sendable, Codable, Equatable {
    public var start: Date
    public var activity: MotionActivity

    public init(start: Date, activity: MotionActivity) {
        self.start = start
        self.activity = activity
    }
}

/// 再生した時間帯の歩数と動きの種類。iPhone はアプリが動いていなくても記録しているので、
/// 位置が届かなかった間・アプリが終了していた間も、歩いていたか・止まっていたか・乗り物かが分かる。
///
/// 向きは分からないので、道の形は位置と地図で決め、これは「どの候補が正しいか」を決めるのに使う:
/// - 点がまばらな区間: 実際に歩いた距離にいちばん近い道を選ぶ（ふつうの速さの見積もりより正確）
/// - 歩数がない間: その場にいたとみなし、GPS の揺れで軌跡がふらつかないようにする
/// - 乗り物・自転車: 歩く道に合わせない・速さの上限を変える。歩いていた速い区間は電車にしない
public struct MotionTimeline: Sendable, Codable, Equatable {
    public var steps: [StepBucket] {
        didSet { stepBoundsAreOrdered = Self.hasOrderedStepBounds(steps) }
    }
    public var activities: [ActivitySpan] {
        didSet { activityStartsAreOrdered = Self.hasOrderedActivityStarts(activities) }
    }
    /// 動きの種類が分かっている終わりの時刻（最後の切り替わりから、ここまで続いたとみなす）
    public var end: Date
    private var stepBoundsAreOrdered: Bool
    private var activityStartsAreOrdered: Bool

    /// 歩数が見積もれないときの歩幅（m）
    public static let defaultStride: Double = 0.7

    public init(steps: [StepBucket], activities: [ActivitySpan], end: Date) {
        self.init(storedSteps: steps.sorted { $0.start < $1.start },
                  storedActivities: activities.sorted { $0.start < $1.start }, end: end)
    }

    private init(storedSteps: [StepBucket], storedActivities: [ActivitySpan], end: Date) {
        steps = storedSteps
        activities = storedActivities
        self.end = end
        stepBoundsAreOrdered = Self.hasOrderedStepBounds(storedSteps)
        activityStartsAreOrdered = Self.hasOrderedActivityStarts(storedActivities)
    }

    private enum CodingKeys: String, CodingKey { case steps, activities, end }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(storedSteps: try container.decode([StepBucket].self, forKey: .steps),
                  storedActivities: try container.decode([ActivitySpan].self, forKey: .activities),
                  end: try container.decode(Date.self, forKey: .end))
    }

    private static func hasOrderedStepBounds(_ steps: [StepBucket]) -> Bool {
        steps.indices.dropFirst().allSatisfy { index in
            steps[index - 1].start <= steps[index].start && steps[index - 1].end <= steps[index].end
        }
    }

    private static func hasOrderedActivityStarts(_ activities: [ActivitySpan]) -> Bool {
        activities.indices.dropFirst().allSatisfy { activities[$0 - 1].start <= activities[$0].start }
    }

    private func firstIndex(afterPrefixIn count: Int, where belongsToPrefix: (Int) -> Bool) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if belongsToPrefix(middle) { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    public var isEmpty: Bool { steps.isEmpty && activities.isEmpty }

    // MARK: - 歩数

    /// その間の歩数（時間の重なりで按分）。歩数計の記録がその間をおおよそ覆っていなければ nil
    public func stepCount(from a: Date, to b: Date) -> Double? {
        prorated(from: a, to: b) { Double($0.steps) }
    }

    /// その間に歩いた距離（m）。歩数計の距離がなければ歩数×歩幅で見積もる
    public func walkedDistance(from a: Date, to b: Date) -> Double? {
        prorated(from: a, to: b) { $0.distance ?? Double($0.steps) * Self.defaultStride }
    }

    private func prorated(from a: Date, to b: Date, value: (StepBucket) -> Double) -> Double? {
        guard b > a else { return nil }
        // 長い履歴では開始地点を二分探索する。端点の順が異なる既存データも従来どおり扱う。
        let first = stepBoundsAreOrdered ? firstIndex(afterPrefixIn: steps.count) { steps[$0].end <= a } : 0
        var total = 0.0
        var covered = 0.0
        for bucket in steps[first...] {
            if stepBoundsAreOrdered && bucket.start >= b { break }
            guard bucket.end > a, bucket.start < b else { continue }
            let length = bucket.end.timeIntervalSince(bucket.start)
            guard length > 0 else { continue }
            let overlap = min(bucket.end, b).timeIntervalSince(max(bucket.start, a))
            total += value(bucket) * overlap / length
            covered += overlap
        }
        // 記録が半分も覆っていない（許可がない・記録が残っていない）なら分からない
        return covered >= b.timeIntervalSince(a) * 0.5 ? total : nil
    }

    // MARK: - 動きの種類

    /// その間にいちばん長く続いた動きの種類（分からない間は数えない）。記録がなければ nil
    public func dominantActivity(from a: Date, to b: Date) -> MotionActivity? {
        guard b > a else { return activity(at: a) }
        let first = activityStartsAreOrdered ? max(0, firstActivity(after: a) - 1) : 0
        var shares: [MotionActivity: TimeInterval] = [:]
        for k in activities.indices.dropFirst(first) {
            let span = activities[k]
            if activityStartsAreOrdered && span.start >= b { break }
            let spanEnd = k + 1 < activities.count ? activities[k + 1].start : end
            let overlap = min(spanEnd, b).timeIntervalSince(max(span.start, a))
            guard overlap > 0, span.activity != .unknown else { continue }
            shares[span.activity, default: 0] += overlap
        }
        return shares.max { $0.value < $1.value }?.key
    }

    /// その時刻の動きの種類
    public func activity(at t: Date) -> MotionActivity? {
        guard t <= end else { return nil }
        guard activityStartsAreOrdered else { return activities.last { $0.start <= t }?.activity }
        let index = firstActivity(after: t)
        return index > 0 ? activities[index - 1].activity : nil
    }

    private func firstActivity(after time: Date) -> Int {
        firstIndex(afterPrefixIn: activities.count) { activities[$0].start <= time }
    }

    /// 乗り物（車・電車・バス）に乗っていたか
    public func isRiding(from a: Date, to b: Date) -> Bool {
        dominantActivity(from: a, to: b) == .automotive
    }

    /// その場にいたか: 歩数がほとんどなく、乗り物・自転車でもない（乗り物では歩かずに動く）。
    /// 歩数の記録がなければ false
    public func isStill(from a: Date, to b: Date) -> Bool {
        guard let steps = stepCount(from: a, to: b) else { return false }
        let activity = dominantActivity(from: a, to: b)
        guard activity != .automotive, activity != .cycling else { return false }
        // 足踏みや身じろぎで数歩は数えられる
        return steps <= 2 + b.timeIntervalSince(a) * 0.05
    }

    /// 歩いていた（歩数が、ふつうに歩くときの半分以上の割合で数えられている）か
    public func isWalking(from a: Date, to b: Date) -> Bool {
        guard let steps = stepCount(from: a, to: b), b > a else { return false }
        return steps / b.timeIntervalSince(a) >= 0.8
    }
}
