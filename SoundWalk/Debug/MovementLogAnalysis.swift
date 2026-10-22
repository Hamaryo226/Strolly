import CoreLocation
import Foundation
import MapKit
import SoundWalkCore

/// 開発用: 移動ログに付ける見立て。時刻と場所を言わなくても、どこを見ればよいか分かるようにする:
/// - `timeline`: 1日の流れ（止まっていた・歩いた・電車・乗り物・記録なし）を、時刻と場所の名前付きで
/// - `issues`: 補正がおかしいかもしれない所（電車らしいのに線路に合わせていない・補正後のルートが記録から離れた・
///   再生中に位置が取れていない・位置が飛んだ・道沿いに補正できなかった・記録できなかった曲）
/// - `rides`: 電車かもしれない範囲ごとの見分けの結果と理由（線路からの離れ方など）
///
/// 場所の名前は、近くの駅（OpenStreetMap）か、住所（iPhone の逆ジオコーディング）。線路の網も読み直すので、
/// 書き出すときに通信する
enum MovementLogAnalysis {
    struct Analysis: Encodable {
        let readme: [String]
        let timeline: [TimelineEntry]
        let issues: [Issue]
        let rides: [Ride]
    }

    struct TimelineEntry: Encodable {
        let from: String
        let to: String
        /// stay（止まっていた）・walk（歩いた）・train（電車。線路に合わせた）・vehicle（電車ではない乗り物）・noData（記録なし）
        let kind: String
        let minutes: Double
        let distanceMeters: Int
        let fromPlace: String?
        let toPlace: String?
        let songs: [String]
    }

    struct Issue: Encodable {
        let time: String
        let endTime: String?
        /// 種類（rideNotOnRails・partlyOnRails・railsUnavailable・routeOffRecord・gpsGap・gpsJump・
        /// roadUnmatched・failedPlay・appAsleep・playNotRecorded）
        let kind: String
        let message: String
        /// そのときの1日の流れの種類（train・walk・stay・vehicle・noData）。電車の途中で起きたかなどが分かる
        var during: String?
        let place: String?
        let lat: Double
        let lon: Double
        let song: String?
        let playID: UUID?
    }

    struct Ride: Encodable {
        let from: String
        let to: String
        let fromPlace: String?
        let toPlace: String?
        let source: String
        let outcome: String
        let km: Double
        let kmh: Double
        let railCoverage: Double
        let medianOffset: Int?
        let p80Offset: Int?
        let pointCount: Int
    }

    /// 1曲分の、見立てに使う情報（`TrackPlayRecord` から写したもの）
    struct PlayInfo {
        let playID: UUID
        let title: String
        let status: String
        let failureReason: String?
        let discardReason: String?
        let roadMatch: String?
        let start: Date
        let end: Date
        let route: PlayRoute?
        let rawRoute: PlayRoute?
    }

    /// 再生状態の記録（取れた時刻と、再生中だったか）
    struct SnapshotInfo {
        let time: Date
        let isPlaying: Bool
    }

    static let readme = [
        "Footnote の移動ログ（開発用）。時刻はすべて端末の時間帯。",
        "timeline: 1日の流れ。kind は stay（止まっていた）/walk（歩いた）/train（線路に合わせた電車）/vehicle（電車ではない乗り物）/noData（位置の記録なし。何も再生していない間は記録しない）。",
        "issues: 補正がおかしいかもしれない所を自動で拾ったもの。まずここを見る。during はそのときの timeline の kind（電車の途中で起きたかなど）。",
        "rides: 電車かもしれない範囲ごとの見分けの結果。outcome が rail 以外なら、medianOffset/p80Offset（線路からの離れ方 m）が理由の手がかり。電車とみなす基準は中央値50m・8割100m（乗り物と分かっていれば60m・120m）。",
        "appAsleep・playNotRecorded の issue は、補正ではなく記録そのものが取れていない所（アプリが iOS に眠らされていた・聴いた曲を記録しなかった）。events に、記録を始めたときのアプリの状態（active=前面・background=裏で起こされた）と、位置の取り方の切り替え（locating on/off）・眠らされていた間（suspended）がある。",
        "locations/snapshots/plays: 生の記録。plays の route は補正後、rawRoute は補正前（GPS のまま）。",
    ]

    static func analyze(points: [TimedCoordinate], plays: [PlayInfo], snapshots: [SnapshotInfo],
                        events: [AppEventLog.Event], motion: MotionTimeline?) async -> Analysis {
        let places = PlaceNamer()
        let matcher = TransitMatcher(motion: motion)
        let rails = OverpassRailProvider.shared

        // 電車かもしれない範囲ごとに、その辺りの線路の網を読んで見分け直す
        var rides: [(RideDiagnosis, RailNetwork?)] = []
        var railSpans: [(start: Date, end: Date)] = []
        for candidate in matcher.diagnose(points, network: nil) {
            let inside = points.filter { $0.timestamp >= candidate.start && $0.timestamp <= candidate.end }
            let window = points.filter {
                $0.timestamp >= candidate.start.addingTimeInterval(-600) && $0.timestamp <= candidate.end.addingTimeInterval(600)
            }
            let network = await railNetwork(around: inside.map(\.coordinate), rails: rails)
            let found = matcher.diagnose(window, network: network)
                .min { abs($0.start.timeIntervalSince(candidate.start)) < abs($1.start.timeIntervalSince(candidate.start)) }
            rides.append((found ?? candidate, network))
            if let network {
                railSpans += matcher.railSpans(window, network: network)
                    .filter { $0.end > candidate.start && $0.start < candidate.end }
            }
            if let network { await places.add(network) }
        }
        let vehicleSpans = rides.filter { $0.0.outcome != .rail }.map { ($0.0.start, $0.0.end) }

        let timeline = await makeTimeline(points: points, plays: plays, railSpans: railSpans,
                                          vehicleSpans: vehicleSpans, places: places)
        var issues: [Issue] = []
        for (ride, _) in rides { if let issue = await rideIssue(ride, places: places) { issues.append(issue) } }
        issues += await playIssues(plays, points: points, places: places)
        issues += await jumpIssues(points, places: places)
        issues += await asleepIssues(snapshots, events: events, points: points, places: places)
        issues += await unrecordedIssues(plays, points: points, places: places)
        issues.sort { $0.time < $1.time }
        for k in issues.indices {
            issues[k].during = timeline.first { $0.from <= issues[k].time && issues[k].time <= $0.to }?.kind
        }

        var rideEntries: [Ride] = []
        for (ride, _) in rides {
            rideEntries.append(Ride(from: clock(ride.start), to: clock(ride.end),
                                    fromPlace: await places.name(ride.startPoint),
                                    toPlace: await places.name(ride.endPoint),
                                    source: ride.source.rawValue, outcome: ride.outcome.rawValue,
                                    km: (ride.distance / 100).rounded() / 10, kmh: (ride.averageSpeed * 36).rounded() / 10,
                                    railCoverage: (ride.railCoverage * 100).rounded() / 100,
                                    medianOffset: ride.medianOffset.map { Int($0.rounded()) },
                                    p80Offset: ride.p80Offset.map { Int($0.rounded()) }, pointCount: ride.pointCount))
        }
        return Analysis(readme: readme, timeline: timeline, issues: issues, rides: rideEntries)
    }

    // MARK: - 1日の流れ

    private static func makeTimeline(points: [TimedCoordinate], plays: [PlayInfo],
                                     railSpans: [(start: Date, end: Date)], vehicleSpans: [(Date, Date)],
                                     places: PlaceNamer) async -> [TimelineEntry] {
        guard points.count >= 2 else { return [] }
        let stays = stayRanges(points)
        // 点と点の間ごとに種類を決め、同じ種類が続く所をまとめる
        func kind(_ k: Int) -> String {
            let a = points[k], b = points[k + 1]
            let mid = a.timestamp.addingTimeInterval(b.timestamp.timeIntervalSince(a.timestamp) / 2)
            if b.timestamp.timeIntervalSince(a.timestamp) > 600 { return "noData" }
            if railSpans.contains(where: { mid >= $0.start && mid <= $0.end }) { return "train" }
            if vehicleSpans.contains(where: { mid >= $0.0 && mid <= $0.1 }) { return "vehicle" }
            if stays.contains(where: { $0.contains(k) && $0.contains(k + 1) }) { return "stay" }
            return "walk"
        }
        var runs: [(kind: String, from: Int, to: Int)] = []
        for k in 0..<(points.count - 1) {
            let current = kind(k)
            if let last = runs.last, last.kind == current {
                runs[runs.count - 1].to = k + 1
            } else {
                runs.append((current, k, k + 1))
            }
        }
        // 1分に満たない歩き・止まりを、前後が同じ種類ならそちらに含める（電車の停車・信号待ちなど）
        var k = 1
        while k < runs.count - 1 {
            let run = runs[k]
            let seconds = points[run.to].timestamp.timeIntervalSince(points[run.from].timestamp)
            if seconds < 60, runs[k - 1].kind == runs[k + 1].kind, run.kind != "noData" {
                runs[k - 1].to = runs[k + 1].to
                runs.removeSubrange(k...(k + 1))
            } else {
                k += 1
            }
        }
        var entries: [TimelineEntry] = []
        for run in runs {
            let a = points[run.from], b = points[run.to]
            let slice = points[run.from...run.to]
            let distance = zip(slice, slice.dropFirst()).reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
            let songs = plays.filter { $0.end > a.timestamp && $0.start < b.timestamp }.map(\.title)
            let noData = run.kind == "noData"
            entries.append(TimelineEntry(from: clock(a.timestamp), to: clock(b.timestamp), kind: run.kind,
                                         minutes: (b.timestamp.timeIntervalSince(a.timestamp) / 6).rounded() / 10,
                                         distanceMeters: noData ? Int(a.coordinate.distance(to: b.coordinate)) : Int(distance),
                                         fromPlace: await places.name(a.coordinate),
                                         toPlace: run.kind == "stay" ? nil : await places.name(b.coordinate),
                                         songs: Array(songs.prefix(8))))
        }
        return entries
    }

    /// 止まっていた範囲（100m 以内に5分以上いた）。点の添字
    private static func stayRanges(_ points: [TimedCoordinate]) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        var i = 0
        while i < points.count {
            var j = i
            while j + 1 < points.count, points[j + 1].coordinate.distance(to: points[i].coordinate) <= 100,
                  points[j + 1].timestamp.timeIntervalSince(points[j].timestamp) <= 600 {
                j += 1
            }
            if points[j].timestamp.timeIntervalSince(points[i].timestamp) >= 300 {
                result.append(i...j)
                i = j + 1
            } else {
                i += 1
            }
        }
        return result
    }

    // MARK: - 気になる所

    private static func rideIssue(_ ride: RideDiagnosis, places: PlaceNamer) async -> Issue? {
        let speed = String(format: "%.0fkm/h", ride.averageSpeed * 3.6)
        let km = String(format: "%.1fkm", ride.distance / 1000)
        let offsets = ride.medianOffset.map { m in
            String(format: "線路からの離れ方 中央値%.0fm・8割%.0fm", m, ride.p80Offset ?? 0)
        }
        let message: String
        let kind: String
        switch ride.outcome {
        case .rail:
            return nil
        case .partlyRail:
            kind = "partlyOnRails"
            message = "電車らしい動き（平均\(speed)・\(km)）のうち、\(Int(ride.railCoverage * 100))%だけ線路に合わせ、残りは道沿いにした"
                + (offsets.map { "（\($0)）" } ?? "")
        case .notAlongRails:
            kind = "rideNotOnRails"
            message = "電車らしい動き（平均\(speed)・\(km)）なのに線路に合わせなかった: 点が線路から離れていた"
                + (offsets.map { "（\($0)）" } ?? "")
        case .noRailPath:
            kind = "rideNotOnRails"
            message = "電車らしい動き（平均\(speed)・\(km)）なのに線路に合わせなかった: 乗り降りの所の近く（200m）に線路がない、または線路沿いにつながらない"
        case .notBetweenStations:
            kind = "rideNotOnRails"
            message = "駅から駅への移動かもしれない（平均\(speed)・\(km)）が、両端が別々の駅の近く（300m）ではなかった"
        case .railsUnavailable:
            kind = "railsUnavailable"
            message = "電車らしい動き（平均\(speed)・\(km)）があったが、線路の網を読めず見分けられなかった"
        }
        // 速い車・バスはよくあるので、短く遅いものは拾わない
        if ride.outcome == .notAlongRails, ride.distance < 1500 { return nil }
        return Issue(time: clock(ride.start), endTime: clock(ride.end), kind: kind, message: message,
                     place: await places.name(ride.startPoint), lat: ride.startPoint.latitude, lon: ride.startPoint.longitude,
                     song: nil, playID: nil)
    }

    private static func playIssues(_ plays: [PlayInfo], points: [TimedCoordinate], places: PlaceNamer) async -> [Issue] {
        var issues: [Issue] = []
        for play in plays {
            // 記録できなかった曲
            if play.status == "failed" {
                let at = points.last { $0.timestamp <= play.start }?.coordinate ?? points.first?.coordinate
                if let at {
                    issues.append(Issue(time: clock(play.start), endTime: clock(play.end), kind: "failedPlay",
                                        message: "最後まで聴いたが記録できなかった: \(play.failureReason ?? "理由不明")",
                                        place: await places.name(at), lat: at.latitude, lon: at.longitude,
                                        song: play.title, playID: play.playID))
                }
            }
            guard play.status == "processed" else { continue }
            // 道沿いに補正できなかった
            if let roadMatch = play.roadMatch, roadMatch == "unmatched" || roadMatch == "partial",
               let at = play.route?.segments.first?.points.first?.coordinate {
                issues.append(Issue(time: clock(play.start), endTime: clock(play.end), kind: "roadUnmatched",
                                    message: roadMatch == "partial" ? "一部の区間を道沿いに補正できなかった（GPS のまま）"
                                        : "道沿いに補正できなかった（GPS のまま）",
                                    place: await places.name(at), lat: at.latitude, lon: at.longitude,
                                    song: play.title, playID: play.playID))
            }
            // 補正後のルートが、記録した位置（補正前）から大きく離れた所
            if let route = play.route, let raw = play.rawRoute {
                let corrected = route.segments.flatMap(\.points)
                var run: [(TimedCoordinate, Double)] = []
                func flush() async {
                    defer { run = [] }
                    guard run.count >= 3, let worst = run.max(by: { $0.1 < $1.1 }) else { return }
                    issues.append(Issue(time: clock(run[0].0.timestamp), endTime: clock(run[run.count - 1].0.timestamp),
                                        kind: "routeOffRecord",
                                        message: String(format: "補正後のルートが、記録した位置から最大%.0fm離れた（%d点）", worst.1, run.count),
                                        place: await places.name(worst.0.coordinate), lat: worst.0.coordinate.latitude,
                                        lon: worst.0.coordinate.longitude, song: play.title, playID: play.playID))
                }
                for p in raw.segments.flatMap(\.points) {
                    guard let q = PlayRoute.interpolate(corrected, at: p.timestamp) else { continue }
                    let d = p.coordinate.distance(to: q)
                    if d > 80 { run.append((p, d)) } else { await flush() }
                }
                await flush()
            }
            // 再生中に位置が取れていない間
            let inside = points.filter { $0.timestamp >= play.start && $0.timestamp <= play.end }
            for (a, b) in zip(inside, inside.dropFirst()) where b.timestamp.timeIntervalSince(a.timestamp) >= 120 {
                let minutes = b.timestamp.timeIntervalSince(a.timestamp) / 60
                issues.append(Issue(time: clock(a.timestamp), endTime: clock(b.timestamp), kind: "gpsGap",
                                    message: String(format: "再生中に%.1f分、位置が取れていない（%.0fm 先で再開）",
                                                    minutes, a.coordinate.distance(to: b.coordinate)),
                                    place: await places.name(a.coordinate), lat: a.coordinate.latitude,
                                    lon: a.coordinate.longitude, song: play.title, playID: play.playID))
            }
        }
        return issues
    }

    /// 再生中なのにアプリが眠らされていた所（再生の様子が2分以上届いていない。近いものはまとめる）
    private static func asleepIssues(_ snapshots: [SnapshotInfo], events: [AppEventLog.Event],
                                     points: [TimedCoordinate], places: PlaceNamer) async -> [Issue] {
        var ranges: [(start: Date, end: Date, gaps: Int, seconds: Double)] = []
        for (a, b) in zip(snapshots, snapshots.dropFirst()) where a.isPlaying {
            let gap = b.time.timeIntervalSince(a.time)
            guard gap >= 120 else { continue }
            if let last = ranges.last, a.time.timeIntervalSince(last.end) < 180 {
                ranges[ranges.count - 1].end = b.time
                ranges[ranges.count - 1].gaps += 1
                ranges[ranges.count - 1].seconds += gap
            } else {
                ranges.append((a.time, b.time, 1, gap))
            }
        }
        var issues: [Issue] = []
        for range in ranges {
            // 眠らされた理由の手がかり: その前に記録を始めたときのアプリの状態と、位置の取り方
            let started = events.last { $0.event == "recordingStarted" && $0.t <= range.start }
            let locating = events.last { $0.event == "locating" && $0.t <= range.start }
            var clues: [String] = []
            if let started {
                clues.append("記録を始めたのは\(clock(started.t))・" + (started.appState == "background" ? "裏で起こされて" : "前面で"))
            } else if events.isEmpty {
                clues.append("記録を始めたときの様子は分からない（この記録より後の版から残す）")
            }
            if let locating { clues.append("位置の取り方は\(locating.detail == "on" ? "連続" : "休止")（\(clock(locating.t))から）") }
            guard let at = points.last(where: { $0.timestamp <= range.start })?.coordinate ?? points.first?.coordinate
            else { continue }
            let minutes = Int((range.seconds / 60).rounded())
            issues.append(Issue(time: clock(range.start), endTime: clock(range.end), kind: "appAsleep",
                                message: "曲を再生していたのに、アプリが眠らされていた（\(range.gaps)回・計\(minutes)分、位置も再生の様子も取れていない）"
                                    + (clues.isEmpty ? "" : "。" + clues.joined(separator: "、")),
                                place: await places.name(at), lat: at.latitude, lon: at.longitude,
                                song: nil, playID: nil))
        }
        return issues
    }

    /// 聴いていたのに記録しなかった曲（飛ばした・巻き戻したものは除く）
    private static func unrecordedIssues(_ plays: [PlayInfo], points: [TimedCoordinate], places: PlaceNamer) async -> [Issue] {
        var issues: [Issue] = []
        for play in plays where play.status == "discarded" {
            let message: String
            switch play.discardReason {
            case "unverifiableGap":
                message = "聴いていたが、途中の再生の様子が取れず（アプリが眠らされていた・通信が切れた）、聴き通したか確かめられないので記録しなかった"
            case "recordingStopped":
                message = "聴いている途中で記録が止まった（アプリが終了した・記録を止めた）"
            default:
                continue
            }
            guard let at = points.last(where: { $0.timestamp <= play.start })?.coordinate ?? points.first?.coordinate else { continue }
            issues.append(Issue(time: clock(play.start), endTime: clock(play.end), kind: "playNotRecorded", message: message,
                                place: await places.name(at), lat: at.latitude, lon: at.longitude,
                                song: play.title, playID: play.playID))
        }
        return issues
    }

    /// 位置が飛んだ所（300m 以上を、時速250km より速く）
    private static func jumpIssues(_ points: [TimedCoordinate], places: PlaceNamer) async -> [Issue] {
        var issues: [Issue] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let d = a.coordinate.distance(to: b.coordinate)
            let dt = max(b.timestamp.timeIntervalSince(a.timestamp), 0.1)
            guard d >= 300, d / dt > 70 else { continue }
            issues.append(Issue(time: clock(a.timestamp), endTime: clock(b.timestamp), kind: "gpsJump",
                                message: String(format: "位置が飛んだ（%.0fm を %.0f秒）", d, dt),
                                place: await places.name(a.coordinate), lat: a.coordinate.latitude,
                                lon: a.coordinate.longitude, song: nil, playID: nil))
        }
        return issues
    }

    // MARK: - 線路・場所

    private static func railNetwork(around points: [GeoPoint], rails: OverpassRailProvider) async -> RailNetwork? {
        guard let first = points.first else { return nil }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for p in points {
            south = min(south, p.latitude); north = max(north, p.latitude)
            west = min(west, p.longitude); east = max(east, p.longitude)
        }
        let margin = 400.0
        let dLat = margin / 111_320
        let dLon = margin / (111_320 * max(cos(first.latitude * .pi / 180), 0.1))
        let network = try? await rails.network(southWest: GeoPoint(latitude: south - dLat, longitude: west - dLon),
                                               northEast: GeoPoint(latitude: north + dLat, longitude: east + dLon))
        return network?.isEmpty == false ? network : nil
    }

    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

/// 場所の名前。近くの駅（400m 以内）があれば「〇〇駅付近」、なければ住所（逆ジオコーディング。回数を絞る）
private actor PlaceNamer {
    private var networks: [RailNetwork] = []
    private var cache: [String: String] = [:]
    private var lookups = 0
    /// 逆ジオコーディングの回数の上限（短い間に多く問い合わせると断られる）
    private let maxLookups = 45

    func add(_ network: RailNetwork) {
        networks.append(network)
    }

    func name(_ point: GeoPoint) async -> String? {
        let station = networks.compactMap { $0.stationName(near: point, within: 400) }.min { $0.distance < $1.distance }
        if let station { return "\(station.name)駅付近" }
        // 200m ほどの格子で覚える
        let key = String(format: "%.3f,%.3f", point.latitude, point.longitude)
        if let known = cache[key] { return known }
        guard lookups < maxLookups else { return nil }
        lookups += 1
        let name = await Self.reverseGeocode(point)
        if let name { cache[key] = name }
        return name
    }

    private static func reverseGeocode(_ point: GeoPoint) async -> String? {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = Locale(identifier: "ja_JP")
            guard let item = try? await request.mapItems.first else { return nil }
            return item.address?.shortAddress ?? item.address?.fullAddress
        } else {
            guard let mark = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "ja_JP")).first
            else { return nil }
            return [mark.locality, mark.subLocality, mark.thoroughfare].compactMap { $0 }.joined()
        }
    }
}
