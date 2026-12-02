import Foundation

/// 前面へ戻ったとき、同じアプリ内キューの再生を再開できるか判定する。
public enum PlaybackWakeRecovery {
    public enum Status { case playing, paused, stopped, interrupted, other }
    public enum Interruption { case unknown, permitsResume, blocksResume }

    public struct Position {
        public let session: UInt64
        public let entryID: String
        public let seconds: TimeInterval

        public init(session: UInt64, entryID: String, seconds: TimeInterval) {
            self.session = session
            self.entryID = entryID
            self.seconds = seconds
        }

        public func matches(_ other: Position) -> Bool {
            session == other.session && entryID == other.entryID
        }
    }

    public static func shouldResume(from before: Position, to current: Position, status: Status,
                                    duration: TimeInterval?, interruption: Interruption) -> Bool {
        guard before.matches(current), interruption != .blocksResume,
              before.seconds.isFinite, current.seconds.isFinite, before.seconds >= 0, current.seconds >= 0 else { return false }
        if let duration, duration.isFinite,
           max(before.seconds, current.seconds) >= duration - 1 { return false }

        switch status {
        case .playing, .other, .stopped: return false
        case .paused, .interrupted:
            // 通知なしの場合、裏で再生が進んでから一時停止した曲は再開しない。
            return interruption == .permitsResume || abs(current.seconds - before.seconds) <= 0.75
        }
    }
}
