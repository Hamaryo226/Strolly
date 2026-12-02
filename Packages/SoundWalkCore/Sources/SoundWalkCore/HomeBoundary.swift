import Foundation

/// 自宅の境界付近で出入りが繰り返されないよう、到着と出発で半径を分ける。
public enum HomeBoundary {
    public static let arrivalMeters: Double = 150
    public static let departureMeters: Double = 250
    public static let maximumAccuracyMeters: Double = 65

    /// 精度の円全体が境界を越えたときだけ切り替える。古い位置や粗い位置では判断しない。
    public static func isHome(distance: Double, accuracy: Double, age: TimeInterval, previous: Bool?) -> Bool? {
        guard distance.isFinite, accuracy.isFinite, age.isFinite,
              distance >= 0, (0...maximumAccuracyMeters).contains(accuracy), (-5...30).contains(age) else { return previous }
        if distance + accuracy <= arrivalMeters { return true }
        if distance - accuracy >= departureMeters { return false }
        return previous
    }
}
