import CoreMotion
import Foundation
import SoundWalkCore

/// iPhone が記録している歩数と動きの種類を、あとから読む（CoreMotion）。
///
/// 歩数計と動きの判定は、アプリが動いていなくても iPhone が記録し続け、7日分を残している。
/// 常に動かす処理はないので、電池はほとんど使わない。曲を処理するときに、その時間帯の分だけ読む。
/// 許可（モーションとフィットネス）がない・記録がない機種では nil
final class MotionHistory: Sendable {
    /// 歩数を読む間隔（秒）。区間ごとの歩いた距離を按分するので、短いほど細かく分かる
    static let bucketLength: TimeInterval = 20
    /// iPhone が記録を残している期間
    static let retention: TimeInterval = 7 * 24 * 3600

    static var isAvailable: Bool {
        canReadSteps || CMMotionActivityManager.isActivityAvailable()
    }

    static var canReadSteps: Bool { CMPedometer.isStepCountingAvailable() }

    static var authorization: CMAuthorizationStatus { CMPedometer.authorizationStatus() }

    static var isEnabled: Bool { MotionSettings.isEnabled && authorization == .authorized && isAvailable }

    /// 許可の確認を出す（まだ決めていないとき）。答えが出たら呼ぶ
    static func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        if authorization != .notDetermined { return authorization == .authorized }
        // 読もうとすると確認が出る。答えるまで返ってこない
        let pedometer = CMPedometer()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pedometer.queryPedometerData(from: Date().addingTimeInterval(-60), to: Date()) { _, _ in
                continuation.resume()
            }
        }
        return authorization == .authorized
    }

    /// その時間帯の歩数（`bucketLength` ごと）と動きの種類。読めなければ nil
    func timeline(from start: Date, to end: Date, stepStart: Date? = nil) async -> MotionTimeline? {
        guard !Task.isCancelled, Self.isEnabled, end > start,
              Date().timeIntervalSince(start) < Self.retention else { return nil }
        let end = min(end, Date())
        async let steps = stepBuckets(from: stepStart ?? start, to: end)
        async let activities = activitySpans(from: start, to: end)
        let timeline = MotionTimeline(steps: await steps, activities: await activities, end: end)
        return Task.isCancelled || timeline.isEmpty ? nil : timeline
    }

    /// 古い区間を省くときも、残りの20秒区間は従来と同じ時刻で問い合わせる。
    static func bucketStart(containing time: Date, from start: Date) -> Date {
        let buckets = (max(0, time.timeIntervalSince(start)) / bucketLength).rounded(.down)
        return start.addingTimeInterval(buckets * bucketLength)
    }

    private func stepBuckets(from start: Date, to end: Date) async -> [StepBucket] {
        guard Self.canReadSteps else { return [] }
        let pedometer = CMPedometer()
        var buckets: [StepBucket] = []
        var t = start
        while t < end && !Task.isCancelled {
            let next = min(t.addingTimeInterval(Self.bucketLength), end)
            let data: CMPedometerData? = await withCheckedContinuation { continuation in
                pedometer.queryPedometerData(from: t, to: next) { data, _ in continuation.resume(returning: data) }
            }
            if let data {
                buckets.append(StepBucket(start: t, end: next, steps: data.numberOfSteps.intValue,
                                          distance: data.distance?.doubleValue))
            }
            t = next
        }
        return buckets
    }

    private func activitySpans(from start: Date, to end: Date) async -> [ActivitySpan] {
        guard !Task.isCancelled, CMMotionActivityManager.isActivityAvailable() else { return [] }
        let manager = CMMotionActivityManager()
        // その時刻に続いていた動き（もっと前に始まった）も分かるよう、少し前から読む
        let activities: [CMMotionActivity] = await withCheckedContinuation { continuation in
            manager.queryActivityStarting(from: start.addingTimeInterval(-3600), to: end, to: .main) { list, _ in
                continuation.resume(returning: list ?? [])
            }
        }
        guard !Task.isCancelled else { return [] }
        var spans: [ActivitySpan] = []
        for activity in activities {
            let kind = Self.kind(of: activity)
            if spans.last?.activity == kind { continue }
            spans.append(ActivitySpan(start: activity.startDate, activity: kind))
        }
        // 範囲より前のものは、範囲の始まりに続いていた1つだけ残す
        if let firstInside = spans.firstIndex(where: { $0.start >= start }) {
            if firstInside > 1 { spans.removeFirst(firstInside - 1) }
        } else if spans.count > 1 {
            spans.removeFirst(spans.count - 1)
        }
        return spans
    }

    /// 確かさの低い判定は「分からない」として扱う。複数立っているときは、乗り物を優先する
    /// （電車の中で歩いても乗り物のまま。止まっている車の中は stationary と automotive が両方立つ）
    private static func kind(of activity: CMMotionActivity) -> MotionActivity {
        guard activity.confidence != .low else { return .unknown }
        if activity.automotive { return .automotive }
        if activity.cycling { return .cycling }
        if activity.running { return .running }
        if activity.walking { return .walking }
        if activity.stationary { return .stationary }
        return .unknown
    }
}

/// 歩数と動きの種類をルートの補正に使うか（設定）
enum MotionSettings {
    static let key = "motionMatchingEnabled"

    /// 初期値はオン（許可がなければ使わない）
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
