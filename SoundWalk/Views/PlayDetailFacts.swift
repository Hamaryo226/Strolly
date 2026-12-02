import SoundWalkCore

/// 選んだ曲だけ、シートと地図上のシーク位置に使う情報をまとめて計算する。
struct PlayDetailFacts: Sendable {
    let distanceMeters: Double
    let pausePositions: [Int]
    let hasUnknownStretch: Bool
    let hasApproximateEdges: Bool
    var hasMovement: Bool { distanceMeters >= 1 }

    init(route: PlayRoute) {
        distanceMeters = route.distanceMeters
        pausePositions = route.segments.dropLast().map(\.songEndMs)
        hasUnknownStretch = route.unknownStretchCount > 0
        hasApproximateEdges = route.hasApproximateEdges
    }
}
