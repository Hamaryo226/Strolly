import MapKit
import SwiftUI

/// イントロで見せる散歩。原宿 → 表参道 → 外苑前 → いちょう並木の約2.6km を、9曲を聴きながら歩いたことにする。
/// 道は Apple の徒歩の経路から作り、約3mの誤差で点を減らした（イントロで通信しないよう、座標をここに持つ）。
/// 曲はすべて架空（タイトル・アーティスト・ジャケットの色）
enum OnboardingWalk {
    struct Song: Identifiable {
        let id: Int
        let title: String
        let artist: String
        /// ルートの線とジャケットの色（地図の画面の曲の色と同じ並び）
        var color: Color { RoutePalette.color(at: id) }
        /// ルートの上の始まりと終わり（歩き始めからのメートル）
        let start: Double
        let end: Double
        /// 曲の長さ（秒）。プレイヤーの時刻に使う
        let duration: Double
    }

    static let coordinates: [CLLocationCoordinate2D] = [
        (35.670105, 139.702778), (35.669729, 139.702663), (35.669707, 139.702880), (35.669521, 139.703478),
        (35.668698, 139.705251), (35.668743, 139.705453), (35.668654, 139.705628), (35.668576, 139.705605),
        (35.668511, 139.705661), (35.667897, 139.707031), (35.667814, 139.707134), (35.667623, 139.707007),
        (35.667536, 139.707133), (35.665179, 139.712220), (35.665423, 139.712521), (35.668246, 139.715051),
        (35.669061, 139.715681), (35.669171, 139.715665), (35.669323, 139.715794), (35.669377, 139.715929),
        (35.670222, 139.716711), (35.670326, 139.716742), (35.670396, 139.716968), (35.670357, 139.717085),
        (35.670777, 139.718279), (35.671381, 139.719729), (35.671536, 139.719960), (35.671517, 139.720015),
        (35.671779, 139.720656), (35.671853, 139.720690), (35.672047, 139.720618), (35.672222, 139.720637),
        (35.674944, 139.719314), (35.675008, 139.719214), (35.675001, 139.718813),
    ].map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }

    /// 各点までの道のり（メートル）
    static let cumulative: [Double] = {
        var total = 0.0
        var result = [0.0]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            total += MKMapPoint(a).distance(to: MKMapPoint(b))
            result.append(total)
        }
        return result
    }()

    static var length: Double { cumulative.last ?? 0 }

    static let songs: [Song] = {
        let catalog: [(String, String, Double)] = [
            ("Morning Avenue", "Sample Band", 214),
            ("夜明けのプロムナード", "デモ・アーティスト", 247),
            ("Walk This City", "Sample Band", 193),
            ("Side Streets", "The Placeholders", 229),
            ("青い交差点", "デモ・アーティスト", 205),
            ("Ginkgo Lane", "Sample Band", 236),
            ("Slow Return", "The Placeholders", 188),
            ("Last Light", "デモ・アーティスト", 221),
            ("Strolling", "Sample Band", 216),
        ]
        // 歩く速さは一定として、曲の長さの割合でルートを分ける
        let total = catalog.reduce(0) { $0 + $1.2 }
        var start = 0.0
        return catalog.enumerated().map { index, item in
            let end = index == catalog.count - 1 ? length : start + length * item.2 / total
            defer { start = end }
            return Song(id: index, title: item.0, artist: item.1, start: start, end: end, duration: item.2)
        }
    }()

    /// 最初の3曲の終わり（イントロの1・2枚目で見せる所）
    static var firstPart: Double { songs[2].end }

    /// 歩き始めから meters の所の座標
    static func coordinate(at meters: Double) -> CLLocationCoordinate2D {
        let d = min(max(meters, 0), length)
        guard let i = cumulative.lastIndex(where: { $0 <= d }), i < coordinates.count - 1 else {
            return coordinates.last!
        }
        let a = coordinates[i], b = coordinates[i + 1]
        let span = cumulative[i + 1] - cumulative[i]
        let t = span > 0 ? (d - cumulative[i]) / span : 0
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                      longitude: a.longitude + (b.longitude - a.longitude) * t)
    }

    /// from から to までの道の点（両端を含む）
    static func points(from: Double, to: Double) -> [CLLocationCoordinate2D] {
        guard to > from else { return [] }
        let inner = zip(cumulative, coordinates).filter { $0.0 > from && $0.0 < to }.map(\.1)
        return [coordinate(at: from)] + inner + [coordinate(at: to)]
    }

    /// 補正する前の GPS の点（ルートのまわりに、決まった揺れで散らした点。22m ごと）
    static let rawFixes: [(meters: Double, coordinate: CLLocationCoordinate2D)] = stride(from: 0.0, to: length, by: 22).map { d in
        let here = coordinate(at: d), ahead = coordinate(at: d + 5)
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLon = 111_320.0 * cos(here.latitude * .pi / 180)
        // 進む向きに直角な向きへずらす
        let east = (ahead.longitude - here.longitude) * metersPerDegreeLon
        let north = (ahead.latitude - here.latitude) * metersPerDegreeLat
        let norm = max(hypot(east, north), 0.001)
        let offset = sin(d * 0.37) * 9 + sin(d * 0.113 + 1.7) * 7
        let along = cos(d * 0.29) * 4
        let dEast = -north / norm * offset + east / norm * along
        let dNorth = east / norm * offset + north / norm * along
        return (d, CLLocationCoordinate2D(latitude: here.latitude + dNorth / metersPerDegreeLat,
                                          longitude: here.longitude + dEast / metersPerDegreeLon))
    }

    /// from から to までの道を囲む範囲
    static func rect(from: Double, to: Double) -> MKMapRect {
        let pts = points(from: from, to: to).map(MKMapPoint.init)
        let minX = pts.map(\.x).min()!, maxX = pts.map(\.x).max()!
        let minY = pts.map(\.y).min()!, maxY = pts.map(\.y).max()!
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// イントロの4枚（地図の場面でもある）
enum OnboardingScene: Int, CaseIterable, Identifiable {
    case intro, discover, recording, start

    var id: Int { rawValue }

    /// この場面で地図に収める道の範囲
    var mapRect: MKMapRect {
        switch self {
        case .intro, .discover: OnboardingWalk.rect(from: 0, to: OnboardingWalk.firstPart)
        case .recording, .start: OnboardingWalk.rect(from: 0, to: OnboardingWalk.length)
        }
    }

    /// 道のまわりの余白（道の範囲に対する倍率）
    var mapPadding: Double {
        switch self {
        case .intro: 1.2
        case .discover: 1.35
        case .recording, .start: 1.15
        }
    }

    /// 場面が始まってから t 秒の地図の様子。Reduce Motion のときは動かさず、描き終えた様子にする
    func frame(at t: TimeInterval, reduceMotion: Bool) -> OnboardingRouteFrame {
        let walk = OnboardingWalk.self
        let first = walk.firstPart
        let pulse = reduceMotion ? 0 : t.truncatingRemainder(dividingBy: 1.8) / 1.8
        switch self {
        case .intro:
            let drawn = reduceMotion ? first : first * Self.ease((t - 0.5) / 3.2)
            return OnboardingRouteFrame(drawn: drawn, pulse: pulse)
        case .discover:
            // 最初の3曲を順に再生していく。再生位置の印が、その曲を聴いた道の上を進む
            let perSong = 3.6
            let index = reduceMotion ? 1 : Int(t / perSong) % 3
            let progress = reduceMotion ? 0.45 : (t.truncatingRemainder(dividingBy: perSong)) / perSong
            let song = walk.songs[index]
            return OnboardingRouteFrame(drawn: first, playhead: song.start + (song.end - song.start) * progress,
                                        current: index, progress: progress, pulse: pulse, showsArtwork: true)
        case .recording:
            // 4曲目から先を歩きながら記録していく。先に GPS の点が現れ、補正したルートがその中を通っていく
            let drawn = reduceMotion ? walk.length : first + (walk.length - first) * Self.ease((t - 0.4) / 6)
            let walking = drawn < walk.length - 0.5
            return OnboardingRouteFrame(drawn: drawn, playhead: walking ? drawn : nil,
                                        current: walk.songs.firstIndex { $0.end > drawn },
                                        rawFrom: first, rawTo: min(drawn + 90, walk.length), pulse: pulse)
        case .start:
            return OnboardingRouteFrame(drawn: walk.length, pulse: pulse)
        }
    }

    /// 0〜1 をなめらかに（両端をゆっくり）
    private static func ease(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// ある瞬間の地図の様子
struct OnboardingRouteFrame {
    /// ルートを描けている所（歩き始めからのメートル）
    var drawn: Double
    /// 再生位置・歩いている人の印の所
    var playhead: Double?
    /// 今の曲の番号
    var current: Int?
    /// 今の曲の再生の進み（0〜1）
    var progress: Double = 0
    /// 補正する前の GPS の点を出す範囲
    var rawFrom: Double = 0
    var rawTo: Double = 0
    /// 再生位置の印の波紋（0〜1）
    var pulse: Double = 0
    /// 曲の始まりの所にジャケットを出すか
    var showsArtwork = false

    /// 記録し終えた曲の数
    var finishedSongs: Int { OnboardingWalk.songs.filter { $0.end <= drawn + 0.5 }.count }
}
