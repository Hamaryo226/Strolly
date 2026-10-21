import Foundation
import SoundWalkCore
import SwiftData

/// 判定しきれなかった曲を、Spotifyの「最近再生した曲」から補う。
///
/// 次の2つを補う:
/// 1. アプリが止まっていた間（スワイプで終了した、iOSに終了された、処理落ちした）に聴いた曲
/// 2. 判定の途中で通信が切れた（観測が途切れて確かめられなかった）・アプリが止まった曲
///
/// - 「最近再生した曲」は再生し終えた時刻（played_at）しか分からないので、
///   その時刻から曲の長さだけさかのぼった区間を、0秒から最後まで続けて鳴った1回の再生とみなす
/// - 2. で、アプリが0秒からの再生を見ていて、その始まりと「再生し終えた時刻 − 曲の長さ」がそろう曲は、
///   止まらず最後まで聴いたと確かめられる（一時停止・シークがあれば終わる時刻がずれる）。
///   その再生を記録に戻す（`isRecovered`。推定ではない）
/// - そろわないもの・1. は確かめられないので `isEstimated` を付け、画面で区別する
/// - アプリが判定し終えた曲（完走・スキップ・シーク）と重なるものは補わない
/// - オフラインで聴いた曲は、Spotifyアプリが通信を取り戻してから届く。届くのが遅れても拾えるよう、
///   確認済みの時刻より少し前から見直す（重なる曲は上の決まりで補わない）
/// - 位置は常時記録で残っているサンプルから切り出す（止まっていた間は前後の記録をつなぐ）。
///   その時間のサンプルがなければ処理失敗になる
@MainActor
final class RecentlyPlayedBackfill {
    private let context: ModelContext
    private let client: SpotifyAPIClient
    private let processingQueue: ProcessingQueue

    /// ここまでの曲は確認済み（Spotifyの played_at）
    private static let cursorKey = "recentlyPlayedCursor"
    /// 補い始めた時刻。これより前の曲は位置の記録がないので見ない
    private static let floorKey = "recentlyPlayedFloor"
    /// 判定済みの曲と同じ曲とみなす時刻のずれ（秒）
    private let matchMargin: TimeInterval = 60
    /// 確認済みの時刻より、これだけ前から見直す（オフラインで聴いた曲が遅れて届くため）
    private let lookback: TimeInterval = 2 * 60 * 60
    /// 0秒からの再生を見ていた時刻と、「再生し終えた時刻 − 曲の長さ」がそろうとみなす幅（秒）。
    /// 観測は始まりより最大でポーリング1回分あとになる
    private let alignEarly: TimeInterval = SpotifyConfig.pollInterval + 8
    private let alignLate: TimeInterval = 5

    init(context: ModelContext, client: SpotifyAPIClient, processingQueue: ProcessingQueue) {
        self.context = context
        self.client = client
        self.processingQueue = processingQueue
    }

    /// 補った件数を返す。「最近再生した曲」を読む許可がないとき（古いログイン）は nil
    @discardableResult
    func run() async -> Int? {
        guard await client.canReadRecentlyPlayed else { return nil }
        let defaults = UserDefaults.standard
        guard let cursor = defaults.object(forKey: Self.cursorKey) as? Date else {
            // 初回。これより前の曲は位置の記録がないので補わない
            defaults.set(Date(), forKey: Self.cursorKey)
            defaults.set(Date(), forKey: Self.floorKey)
            return 0
        }
        let floor = defaults.object(forKey: Self.floorKey) as? Date ?? cursor
        let after = max(floor, cursor.addingTimeInterval(-lookback))
        guard let items = try? await client.recentlyPlayed(after: after) else { return 0 }

        var added = 0
        for item in items.sorted(by: { $0.playedAt < $1.playedAt }) {
            let endedAt = item.playedAt
            let startedAt = endedAt.addingTimeInterval(-Double(item.track.durationMs) / 1000)
            guard !hasJudgedPlay(item.track, from: startedAt, to: endedAt) else { continue }

            let runs = [PlayRun(songStartMs: 0, songEndMs: item.track.durationMs,
                                wallStart: startedAt, wallEnd: endedAt)]
            let play: TrackPlayRecord
            if let interrupted = interruptedPlay(item.track, startedAt: startedAt) {
                // 0秒からの再生を見ていて、止まらず最後まで鳴ったと確かめられた
                play = interrupted
                play.isRecovered = true
                play.discardReason = nil
            } else {
                play = TrackPlayRecord(playID: UUID(), track: item.track, observedAt: startedAt)
                play.isEstimated = true
                context.insert(play)
            }
            play.runs = runs
            play.startedAt = startedAt
            play.endedAt = endedAt
            play.status = .pending
            try? context.save()
            processingQueue.enqueue(playID: play.playID)
            added += 1
        }
        if let latest = items.map(\.playedAt).max(), latest > cursor {
            defaults.set(latest, forKey: Self.cursorKey)
        }
        return added
    }

    /// 確かめきれなかった理由（記録が止まった・観測が途切れた）。この理由で破棄した曲は補う
    private static let interruptedReasons = [DiscardReason.recordingStopped.rawValue,
                                             DiscardReason.unverifiableGap.rawValue]

    /// 判定し終えた曲（完走・スキップ・シーク・補ったもの）があるか。
    /// 確かめきれなかった理由で破棄したもの（記録が止まった・観測が途切れた）は数えない。
    /// 理由が空の記録（完走したもの）は必ず数える（データベースでは空との「等しくない」は成り立たないので、分けて調べる）
    private func hasJudgedPlay(_ track: TrackInfo, from: Date, to: Date) -> Bool {
        overlappingPlays(from: from, to: to)
            .contains { Self.isSameSong($0, track) && !Self.interruptedReasons.contains($0.discardReasonRaw ?? "") }
    }

    /// 時間が大きく重なる再生（重なりが短い方の半分を超える）。一時停止をはさんだ再生は、
    /// 再生履歴の時刻から逆算した区間と始まりがずれるので、始まりの時刻ではなく区間の重なりで比べる。
    /// 同じ曲を続けて2回聴いた（リピート）ときは重ならないので、別の再生として残る
    private func overlappingPlays(from: Date, to: Date) -> [TrackPlayRecord] {
        nearbyPlays(from: from.addingTimeInterval(-60 * 60), to: to.addingTimeInterval(matchMargin)).filter { play in
            let range = Self.timeRange(of: play)
            let overlap = min(range.end, to).timeIntervalSince(max(range.start, from))
            let shorter = min(range.end.timeIntervalSince(range.start), to.timeIntervalSince(from))
            return overlap > max(shorter, 1) * 0.5
        }
    }

    /// 再生の区間。終わりが分からない（途中で破棄した）ものは、見えた時刻から曲の長さの分とみなす
    private static func timeRange(of play: TrackPlayRecord) -> (start: Date, end: Date) {
        let start = play.startedAt ?? play.observedAt
        let end = play.endedAt ?? start.addingTimeInterval(Double(play.durationMs) / 1000)
        return (start, max(end, start.addingTimeInterval(1)))
    }

    /// 確かめきれずに破棄した、0秒からの再生のうち、始まりがそろうもの
    private func interruptedPlay(_ track: TrackInfo, startedAt: Date) -> TrackPlayRecord? {
        nearbyPlays(from: startedAt.addingTimeInterval(-alignLate), to: startedAt.addingTimeInterval(alignEarly))
            .first { $0.status == .discarded && Self.isSameSong($0, track)
                && Self.interruptedReasons.contains($0.discardReasonRaw ?? "") }
    }

    private func nearbyPlays(from: Date, to: Date) -> [TrackPlayRecord] {
        let descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.observedAt >= from && $0.observedAt <= to })
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 同じ曲か。Spotify は同じ曲でも、再生中と再生履歴で別の ID（別のアルバムの版・地域ごとの差し替え）を返すことがあるので、
    /// 曲名とアーティスト名でもそろえる
    static func isSameSong(_ record: TrackPlayRecord, _ track: TrackInfo) -> Bool {
        record.trackID == track.id || (normalized(record.title) == normalized(track.title)
            && normalized(record.artist) == normalized(track.artist))
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !$0.isWhitespace }
    }

    /// 以前の不具合で、アプリが判定した曲と同じ時間に補ってしまった「推定」の再生を消す。
    /// 推定どうしで重なったもの（同じ曲・ほぼ同じ時刻）も1つにする
    /// 一度だけ行う（重ねて補う不具合は直したので、新しい重なりはできない。毎回だと記録が増えるほど起動が重くなる）
    func removeDuplicates() {
        let key = "estimatedDuplicatesRemoved_v2"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        defer { UserDefaults.standard.set(true, forKey: key) }
        let estimated = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.isEstimated }, sortBy: [SortDescriptor(\.observedAt)]))) ?? []
        var removed = 0
        var kept: [TrackPlayRecord] = []
        for play in estimated {
            let start = play.startedAt ?? play.observedAt
            let end = play.endedAt ?? start.addingTimeInterval(Double(play.durationMs) / 1000)
            let track = TrackInfo(id: play.trackID, title: play.title, artist: play.artist, durationMs: play.durationMs)
            let judged = overlappingPlays(from: start, to: end)
                .contains { $0.playID != play.playID && !$0.isEstimated && Self.isSameSong($0, track)
                    && !Self.interruptedReasons.contains($0.discardReasonRaw ?? "") }
            let twin = kept.contains { other in
                Self.isSameSong(other, track)
                    && abs(Self.timeRange(of: other).start.timeIntervalSince(start)) < matchMargin
            }
            if judged || twin {
                context.delete(play)
                removed += 1
            } else {
                kept.append(play)
            }
        }
        if removed > 0 { try? context.save() }
    }
}
