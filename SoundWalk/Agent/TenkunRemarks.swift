import Foundation

/// 点くんの、その時の様子に合わせたひとこと（決まった文から選ぶ。AI は使わないので、どの端末でも出る）。
/// 同じ1時間の間は同じ文を出す（ホームを開くたびに変わって落ち着かないように）
enum TenkunRemarks {
    struct Situation {
        var isRecording: Bool
        var isPausedAtHome: Bool
        /// 再生中の曲（止まっていれば nil）
        var playingTitle: String?
        var playingArtist: String?
        var todayCount: Int
        var todayMeters: Double
        /// 今週いちばん聴いたアーティストと曲数
        var topArtist: (name: String, count: Int)?
        /// 読んだ記録があるか（まだ1曲も記録していなければ false）
        var hasRecords: Bool
        var now = Date()
    }

    struct Remark: Equatable {
        var text: String
        var mood: TenkunFace.Mood
    }

    static func remark(for s: Situation) -> Remark {
        let hour = Calendar.current.component(.hour, from: s.now)
        // 1時間ごとに変わる選び方（日付と時刻から）
        let seed = (Calendar.current.ordinality(of: .day, in: .era, for: s.now) ?? 0) * 24 + hour
        func pick(_ options: [String]) -> String { options[abs(seed) % options.count] }

        if s.isPausedAtHome {
            return Remark(text: pick(["おうちだから記録はお休み中。出かけたらまた付いていくね", "おうちではのんびり。外に出たら記録を始めるよ"]),
                          mood: .sleepy)
        }
        if let title = s.playingTitle {
            let artist = s.playingArtist.map { "（\($0)）" } ?? ""
            if s.isRecording {
                return Remark(text: pick(["「\(title)」\(artist)を聴きながら、道を記録してるよ",
                                          "いい曲だね。「\(title)」の道、ちゃんと覚えておくね"]), mood: .talking)
            }
            return Remark(text: "「\(title)」\(artist)を再生中だよ", mood: .talking)
        }
        if !s.hasRecords {
            return Remark(text: "はじめまして、点くんだよ。曲を聴きながら歩くと、その道を一緒に覚えておくね", mood: .smile)
        }
        if s.todayCount > 0 {
            let distance = s.todayMeters >= 1000 ? String(format: "%.1fkm", s.todayMeters / 1000) : "\(Int(s.todayMeters.rounded()))m"
            if s.todayMeters >= 50 {
                return Remark(text: pick(["今日は\(s.todayCount)曲、\(distance)一緒に歩いたね",
                                          "今日の記録は\(s.todayCount)曲・\(distance)。いい感じ！"]), mood: .smile)
            }
            return Remark(text: "今日は\(s.todayCount)曲記録したよ", mood: .smile)
        }
        if let top = s.topArtist, top.count >= 3 {
            return Remark(text: pick(["今週は\(top.name)をよく聴いてるね（\(top.count)曲）",
                                      "\(top.name)、今週\(top.count)曲も聴いたよ。好きなんだね"]), mood: .smile)
        }
        switch hour {
        case 5..<11:
            return Remark(text: pick(["おはよう。今日はどんな曲で歩く？", "おはよう！朝のお散歩、いい曲と一緒にどう？"]), mood: .smile)
        case 11..<17:
            return Remark(text: pick(["こんにちは。音楽をかけて、ちょっと歩いてみない？", "お昼の散歩にぴったりの曲、探してみる？"]), mood: .smile)
        case 17..<22:
            return Remark(text: pick(["おつかれさま。帰り道のお供に一曲どう？", "こんばんは。夜の散歩も記録するよ"]), mood: .smile)
        default:
            return Remark(text: "夜ふかしだね。ゆっくり休んでね", mood: .sleepy)
        }
    }
}
