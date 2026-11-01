#if DEBUG
import CoreLocation
import Foundation
import SoundWalkCore
import UIKit
import SwiftData

/// 開発用のデモモード（デバッグビルドだけ）。実際に使ったときの見た目を、曲を鳴らさずに確かめる。
///
/// - 疑似再生: `DemoPlayer` が曲を順に「再生」し、ミュージックの代わりに再生状態を流す。
///   再生中のバー・プレイヤー（スキップ・お気に入り・次に再生）・完走の判定と記録がそのまま動く。
///   曲は30秒に縮めてあるので、シミュレータで歩く位置を流せば（docs/development.md）すぐ地図にルートが出る
/// - デモの記録: 今いるあたりに、歩きながら聴いた曲・一時停止をはさんだ曲・立ち止まって聴いた曲を作る。
///   ルートの切り出しや道沿い補正は本物と同じ処理を通る
enum DemoSettings {
    static let playbackKey = "debugDemoPlayback"
    private static let sessionsKey = "debugDemoSessionIDs"
    static var isPlayerAppearanceDemo: Bool { ProcessInfo.processInfo.arguments.contains("--player-appearance-demo") }
    static var artistAppearance: ArtistRef? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--artist-appearance-demo"), index + 1 < args.count,
              AppleMusicPayload.isCatalogID(args[index + 1]) else { return nil }
        return ArtistRef(id: args[index + 1], name: "アーティスト")
    }
    static var isAppearanceDemo: Bool { isPlayerAppearanceDemo || artistAppearance != nil || PhotoVideoShareDemo.isEnabled }

    static var isPlaybackEnabled: Bool {
        get { isAppearanceDemo || UserDefaults.standard.bool(forKey: playbackKey) }
        set { UserDefaults.standard.set(newValue, forKey: playbackKey) }
    }

    static var sessionIDs: [UUID] {
        get { (UserDefaults.standard.stringArray(forKey: sessionsKey) ?? []).compactMap(UUID.init) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString), forKey: sessionsKey) }
    }
}

// MARK: - 疑似再生

/// 曲を順に再生しているふりをする
@MainActor
final class DemoPlayer {
    static let shared = DemoPlayer()

    /// 疑似再生の曲の長さ（ルートが早く出るよう短くする）
    static let songLength: TimeInterval = 30

    private(set) var tracks: [TrackInfo] = DemoTracks.builtIn
    private var index = 0
    /// 今の曲の0秒目が鳴っていた時刻（再生中）
    private var songZero = Date()
    /// 一時停止中の位置（ミリ秒）
    private var pausedAtMs: Int?
    private var saved: Set<String> = []

    /// 記録済みの曲（本物のジャケット付き）があればそれを使う
    func load(from context: ModelContext) {
        if DemoSettings.isPlayerAppearanceDemo {
            tracks = DemoTracks.playerAppearance
            index = 0
            songZero = .now
            pausedAtMs = nil
            return
        }
        let records = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]))) ?? []
        var seen = Set<String>()
        let fromHistory = records.filter { $0.artworkURL != nil && seen.insert($0.trackID).inserted }
            .prefix(20)
            .map { record in
                TrackInfo(id: record.trackID, title: record.title, artist: record.artist, album: record.album,
                          durationMs: Int(Self.songLength * 1000), artworkURL: record.artworkURL, source: .appleMusic)
            }
        // 読み込みを遅らせて確かめるときは、色のジャケットの見本の曲を使う
        if fromHistory.count >= 3, DemoTracks.artworkDelay == nil { tracks = Array(fromHistory) }
        index = 0
        songZero = Date()
        pausedAtMs = nil
    }

    func snapshot(at now: Date = Date()) -> PlaybackSnapshot {
        advanceIfNeeded(at: now)
        let track = tracks[index]
        let ms = pausedAtMs ?? Int(now.timeIntervalSince(songZero) * 1000)
        return PlaybackSnapshot(observedAt: now, content: .track(track), progressMs: ms, isPlaying: pausedAtMs == nil)
    }

    /// 曲の終わりまで来たら次の曲へ（自然な曲送り）
    private func advanceIfNeeded(at now: Date) {
        guard pausedAtMs == nil else { return }
        while now.timeIntervalSince(songZero) * 1000 >= Double(tracks[index].durationMs) {
            songZero = songZero.addingTimeInterval(Double(tracks[index].durationMs) / 1000)
            index = (index + 1) % tracks.count
        }
    }

    func handle(_ command: PlayerCommand) {
        let now = Date()
        advanceIfNeeded(at: now)
        switch command {
        case .next:
            index = (index + 1) % tracks.count
            songZero = now
            pausedAtMs = pausedAtMs == nil ? nil : 0
        case .previous:
            let ms = pausedAtMs ?? Int(now.timeIntervalSince(songZero) * 1000)
            // ミュージックアプリと同じく、3秒より後なら頭出し、それより前なら前の曲
            if ms < 3000 { index = (index - 1 + tracks.count) % tracks.count }
            songZero = now
            pausedAtMs = pausedAtMs == nil ? nil : 0
        case .pause:
            guard pausedAtMs == nil else { return }
            pausedAtMs = Int(now.timeIntervalSince(songZero) * 1000)
        case .play:
            guard let paused = pausedAtMs else { return }
            songZero = now.addingTimeInterval(-Double(paused) / 1000)
            pausedAtMs = nil
        case .seek(let ms):
            let ms = min(max(ms, 0), tracks[index].durationMs - 1)
            if pausedAtMs != nil { pausedAtMs = ms } else { songZero = now.addingTimeInterval(-Double(ms) / 1000) }
        }
    }

    /// 次に再生する曲
    var upNext: [TrackInfo] {
        (1..<min(tracks.count, 11)).map { tracks[(index + $0) % tracks.count] }
    }

    func isSaved(_ trackID: String) -> Bool { saved.contains(trackID) }

    func setSaved(_ isSaved: Bool, trackID: String) {
        if isSaved { saved.insert(trackID) } else { saved.remove(trackID) }
    }
}

/// `DemoPlayer` の再生状態を流す
struct DemoMusicSource: MusicSource {
    var interval: TimeInterval = 3

    func snapshots() -> AsyncStream<PlaybackSnapshot> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                while !Task.isCancelled {
                    continuation.yield(DemoPlayer.shared.snapshot())
                    try? await Task.sleep(for: .seconds(interval))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// 記録がまだないときの曲（ジャケットは色の代わり）
enum DemoTracks {
    /// 通常のPlayerSheetを、アカウントや記録を変更せず縦横・動画・静止画で確認するための2曲。
    static let playerAppearance: [TrackInfo] = {
        let artwork = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/cf/59/3d/cf593d2f-5811-9fdd-e5cd-adca9ed2575a/PCCA_06312_A.jpg/600x600bb.jpg")
        return [TrackInfo(id: "1752992582", title: "LAZY", artist: "a子", album: "GENE", durationMs: 180_000,
                          artworkURL: artwork, source: .appleMusic),
                TrackInfo(id: "demo-static-artwork", title: "静止画の表示確認", artist: "デモ", durationMs: 180_000,
                          artworkURL: artwork, source: .appleMusic)]
    }()

    static let builtIn: [TrackInfo] = [
        ("夜明けのプロムナード", "デモ・アーティスト"), ("Walk This City", "Sample Band"),
        ("交差点のメロディ", "デモ・アーティスト"), ("Morning Loop", "Placeholder"),
        ("坂道と風", "サンプル楽団"), ("Night Avenue", "Sample Band"),
    ].enumerated().map { i, item in
        TrackInfo(id: "demo-\(i)", title: item.0, artist: item.1,
                  durationMs: Int(DemoPlayer.songLength * 1000), artworkURL: slowArtwork(i), source: .appleMusic)
    }

    /// `--demo-artwork-delay <秒>` で起動したときだけ、見本の曲に色のジャケットを付け、読むのを遅らせる
    /// （ジャケットの読み込みが間に合わないときのスケルトンを確かめる。`ArtworkCache` が待つ）
    static var artworkDelay: Double? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--demo-artwork-delay"), index + 1 < arguments.count else { return nil }
        return Double(arguments[index + 1])
    }

    private static func slowArtwork(_ i: Int) -> URL? {
        guard artworkDelay != nil else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-artwork-\(i).png")
        if !FileManager.default.fileExists(atPath: url.path) {
            let hues: [CGFloat] = [0.95, 0.58, 0.12, 0.75, 0.33, 0.05]
            let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { context in
                let colors = [UIColor(hue: hues[i % hues.count], saturation: 0.7, brightness: 0.95, alpha: 1).cgColor,
                              UIColor(hue: hues[i % hues.count] + 0.08, saturation: 0.8, brightness: 0.45, alpha: 1).cgColor]
                let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 600, y: 600), options: [])
                let text = "\(i + 1)" as NSString
                text.draw(at: CGPoint(x: 220, y: 160), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 260),
                                                                      .foregroundColor: UIColor.white])
            }
            try? image.pngData()?.write(to: url)
        }
        return url
    }
}

/// 疑似再生の曲（30秒）に付ける見本の歌詞。Apple Music と同じ形の TTML で、音節ごとの時刻・後ろで重ねて歌う声・
/// デュエットの2人目・長く伸ばす単語・訳・行ごとの時刻の行・括弧で書いた後ろの声・前奏と間奏の「…」を一通り出す
/// （歌詞の表示の確かめ用）
enum DemoLyrics {
    static let ttml = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" \
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word" xml:lang="ja"><head><metadata>\
    <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>\
    <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal"><translations>\
    <translation type="replacement" xml:lang="en"><text for="L1">Lyrics flow here</text><text for="L3">Walk on, keep on walking</text>\
    </translation></translations></iTunesMetadata></metadata></head><body dur="30.000">\
    <div begin="5.000" end="14.000" itunes:songPart="Verse">\
    <p begin="5.000" end="7.600" itunes:key="L1" ttm:agent="v1"><span begin="5.000" end="5.500">ここ</span><span begin="5.500" end="5.800">に</span>\
    <span begin="5.800" end="6.400">歌詞</span><span begin="6.400" end="6.700">が</span><span begin="6.700" end="7.600">流れます</span></p>\
    <p begin="8.000" end="10.600" itunes:key="L2" ttm:agent="v1"><span begin="8.000" end="8.300">Hel</span><span begin="8.300" end="8.600">lo</span> \
    <span begin="8.700" end="9.000">my</span> <span begin="9.000" end="10.600">love</span>\
    <span ttm:role="x-bg"><span begin="9.400" end="9.900">(oh</span> <span begin="9.900" end="10.500">yeah)</span></span></p>\
    <p begin="11.000" end="14.000" itunes:key="L3" ttm:agent="v2"><span begin="11.000" end="11.500">歩い</span><span begin="11.500" end="11.800">て</span>\
    <span begin="11.800" end="13.600">ゆ</span><span begin="13.600" end="14.000">く</span></p></div>\
    <div begin="20.000" end="28.000" itunes:songPart="Chorus">\
    <p begin="20.000" end="22.800" itunes:key="L4" ttm:agent="v1"><span begin="20.000" end="20.400">間奏</span><span begin="20.400" end="20.600">の</span>\
    <span begin="20.600" end="21.000">あと</span><span begin="21.000" end="21.200">の</span><span begin="21.200" end="22.800">歌い出し</span></p>\
    <p begin="22.400" end="25.000" itunes:key="L5" ttm:agent="v2"><span begin="22.400" end="23.000">重ねて</span><span begin="23.000" end="25.000">歌う</span></p>\
    <p begin="25.500" end="28.000" itunes:key="L6" ttm:agent="v1">一時停止すると止まる（止まる）</p></div></body></tt>
    """

    static let lines: [LyricLine] = {
        if ProcessInfo.processInfo.arguments.contains("--lyrics-line-timing-demo") {
            // LRCの行時刻だけで、推定の塗り・浮き・後ろの声の塗りが出ないことを確かめる。
            return LyricsService.parse("""
            [00:05.00]行全体を同じ明るさで表示
            [00:20.00]文字の塗りは進めません（進めません）
            [00:40.00]行の切り替えは時刻に同期
            """) ?? []
        }
        return LyricsService.parseTTML(ttml) ?? []
    }()
}

// MARK: - デモの記録

@MainActor
enum DemoRecords {
    /// 今いるあたりに、デモの記録を1回分作る。
    /// 歩きながら4曲（1曲は途中で一時停止）→ 立ち止まって3曲（同じ場所で聴いた曲のまとまり）
    static func make(context: ModelContext, processingQueue: ProcessingQueue, near center: CLLocationCoordinate2D) {
        let tracks = DemoPlayer.shared.tracks
        let walkingSongs = 4
        let standingSongs = 3
        let songSeconds: TimeInterval = 180
        let speed = 1.4
        let sampleEvery: TimeInterval = 4

        // 今日のうちに収まるよう、今から逆算して始める
        let total = songSeconds * Double(walkingSongs + standingSongs) + 60
        let start = Date().addingTimeInterval(-total)
        let session = RecordingSession(startedAt: start)
        session.endedAt = Date()
        context.insert(session)
        DemoSettings.sessionIDs.append(session.id)

        // 歩く経路: 東 → 北 → 東 → 南 と曲がる（区画を回るような道）
        let headings: [Double] = [90, 0, 90, 180, 90]
        let legSeconds = songSeconds * Double(walkingSongs) / Double(headings.count)
        var position = center
        var t = start
        var samples: [(Date, CLLocationCoordinate2D)] = []
        // 3曲目の後半1分は信号待ち（一時停止）で止まっている
        let pauseFrom = start.addingTimeInterval(songSeconds * 2 + 90)
        let pauseTo = pauseFrom.addingTimeInterval(60)
        let walkEnd = start.addingTimeInterval(songSeconds * Double(walkingSongs) + 60)
        while t <= walkEnd {
            samples.append((t, position))
            let isPausedHere = t >= pauseFrom && t < pauseTo
            if !isPausedHere {
                let elapsed = t.timeIntervalSince(start)
                let heading = headings[min(Int(elapsed / legSeconds), headings.count - 1)] * .pi / 180
                // GPS の揺れを少し入れる
                let jitter = Double.random(in: -1.5...1.5)
                position = position.moved(meters: speed * sampleEvery, heading: heading, sideways: jitter)
            }
            t = t.addingTimeInterval(sampleEvery)
        }
        for (time, coordinate) in samples {
            let sample = LocationSample(sessionID: session.id, timestamp: time,
                                        latitude: coordinate.latitude, longitude: coordinate.longitude,
                                        horizontalAccuracy: 6, speed: speed)
            sample.session = session
            context.insert(sample)
        }

        // 曲。歩いている4曲のあとは、立ち止まって3曲（位置の更新は来ない＝最後の地点に留まる）
        var songStart = start
        for i in 0..<(walkingSongs + standingSongs) {
            var track = tracks[i % tracks.count]
            track.durationMs = Int(songSeconds * 1000)
            let songEnd = songStart.addingTimeInterval(songSeconds)
            let runs: [PlayRun]
            if songStart < pauseFrom && pauseFrom < songEnd {
                // 一時停止をはさんだ曲（止めていた分だけ終わりが遅れる）
                let firstMs = Int(pauseFrom.timeIntervalSince(songStart) * 1000)
                runs = [PlayRun(songStartMs: 0, songEndMs: firstMs, wallStart: songStart, wallEnd: pauseFrom),
                        PlayRun(songStartMs: firstMs, songEndMs: track.durationMs, wallStart: pauseTo,
                                wallEnd: pauseTo.addingTimeInterval(songSeconds - Double(firstMs) / 1000))]
            } else {
                runs = [PlayRun(songStartMs: 0, songEndMs: track.durationMs, wallStart: songStart, wallEnd: songEnd)]
            }
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: runs[0].wallStart)
            play.session = session
            play.runs = runs
            play.startedAt = runs.first?.wallStart
            play.endedAt = runs.last?.wallEnd
            play.status = .pending
            context.insert(play)
            songStart = runs.last!.wallEnd
        }
        try? context.save()
        processingQueue.recoverLeftovers()
    }

    /// デモで作った記録だけを消す（本物の記録は消さない）
    static func removeAll(context: ModelContext) {
        let ids = DemoSettings.sessionIDs
        for id in ids {
            var descriptor = FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            if let session = try? context.fetch(descriptor).first { context.delete(session) }
        }
        DemoSettings.sessionIDs = []
        try? context.save()
    }
}

private extension CLLocationCoordinate2D {
    /// 向き（北が0、東が90度）に進んだ地点。sideways は進む向きに対して横へのずれ（m）
    func moved(meters: Double, heading: Double, sideways: Double) -> CLLocationCoordinate2D {
        let north = meters * cos(heading) - sideways * sin(heading)
        let east = meters * sin(heading) + sideways * cos(heading)
        return CLLocationCoordinate2D(
            latitude: latitude + north / 111_320,
            longitude: longitude + east / (111_320 * cos(latitude * .pi / 180)))
    }
}
#endif
