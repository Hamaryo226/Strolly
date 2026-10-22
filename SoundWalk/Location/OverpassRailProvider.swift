import Foundation
import SoundWalkCore

/// 線路の網を OpenStreetMap から読む（Overpass API。無料の公開API）。
///
/// 電車らしい区間があったルートだけ、その範囲（少し広げた四角）の座標を送って線路を読む（設定画面で説明している）。
/// 普通の鉄道・地下鉄・ライトレール・モノレール・路面電車を読む。車庫（yard）と引き込み線（spur）は読まない
/// （客の乗る電車は走らない。乗り降りの駅の近くにある車庫の線路に合わせてしまうことがある）。
/// 駅（railway=station / halt）の位置も一緒に読む（駅から駅への移動を電車の候補にする）。
///
/// 読んだ線路は、2km 四方ほどのタイルごとに端末に覚えておく（30日）。電車に乗っている間は曲ごとに少しずつ違う範囲を
/// 尋ねるので、範囲そのままで覚えると毎回問い合わせになり、公開のサーバーに断られて線路に合わせられなくなる。
/// タイルなら、同じ路線を通る曲・次の日の同じ通勤は、覚えたタイルで足りる。
/// 公開のサーバーに負担をかけないよう、問い合わせは少し間を空ける
actor OverpassRailProvider: RailNetworkProvider {
    /// 道沿い補正と開発用のログで、覚えたタイルと問い合わせの間隔を分け合う
    static let shared = OverpassRailProvider()

    /// 公開のサーバーは混むことが多いので、順に試す
    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ].compactMap(URL.init(string:))
    /// タイルの大きさ（度）。緯度0.02°・経度0.025°で、日本ではおよそ 2.2km 四方
    private static let tileLat = 0.02
    private static let tileLon = 0.025
    /// 端末に覚えたタイルを使う期間（線路はめったに変わらない）
    private static let tileLifetime: TimeInterval = 30 * 24 * 3600
    private var tiles: [TileKey: Tile] = [:]
    /// どこも混んでいたら、しばらく問い合わせない（そのあいだは道沿いだけで補正し、あとで見分け直す）。
    /// 続けて断られるほど長く待つ（1分から倍々に、最大15分）
    private var pausedUntil = Date.distantPast
    private var failureCount = 0
    /// 問い合わせの間隔（前の問い合わせからこれだけ空ける）
    private let minInterval: TimeInterval = 1.5
    private var lastRequestAt = Date.distantPast
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 40
        config.httpAdditionalHeaders = ["User-Agent": "SoundWalk/1.0 (iOS)"]
        return URLSession(configuration: config)
    }()
    private let directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RailTiles", isDirectory: true)

    struct Failure: Error {}

    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork {
        // 広すぎる範囲は読まない（長距離の移動。読むのに時間がかかり、公開APIに負担をかける）
        guard southWest.distance(to: northEast) <= 60_000 else { throw Failure() }
        let keys = Self.keys(southWest: southWest, northEast: northEast)
        let missing = keys.filter { tile(at: $0) == nil }
        if !missing.isEmpty { try await fetch(missing) }
        let found = keys.compactMap { tile(at: $0) }
        guard found.count == keys.count else { throw Failure() }
        return Self.combine(found)
    }

    /// 足りないタイルをまとめて囲む四角を、1回で問い合わせる
    private func fetch(_ missing: [TileKey]) async throws {
        guard Date() >= pausedUntil else { throw Failure() }
        let minY = missing.map(\.y).min()!, maxY = missing.map(\.y).max()!
        let minX = missing.map(\.x).min()!, maxX = missing.map(\.x).max()!
        let bbox = [Double(minY) * Self.tileLat, Double(minX) * Self.tileLon,
                    Double(maxY + 1) * Self.tileLat, Double(maxX + 1) * Self.tileLon]
            .map { String(format: "%.4f", $0) }.joined(separator: ",")
        let query = """
        [out:json][timeout:30];
        (
          way["railway"~"^(rail|subway|light_rail|monorail|narrow_gauge|tram)$"]["service"!~"^(yard|spur)$"](\(bbox));
          node["railway"~"^(station|halt)$"](\(bbox));
        );
        out body geom;
        """
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "data", value: query)]
        let body = form.percentEncodedQuery?.data(using: .utf8)

        for (attempt, endpoint) in (endpoints + endpoints).enumerated() {
            let wait = minInterval - Date().timeIntervalSince(lastRequestAt)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            lastRequestAt = Date()
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            guard let (data, response) = try? await session.data(for: request) else { continue }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 混んでいる（429・5xx。中身が HTML のエラーのこともある）ときは、少し待って別のサーバーで取り直す
            guard status == 200, let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
                try await Task.sleep(for: .seconds(Double(attempt + 1) * 2))
                continue
            }
            store(decoded, keys: Set((minY...maxY).flatMap { y in (minX...maxX).map { TileKey(y: y, x: $0) } }))
            failureCount = 0
            return
        }
        failureCount += 1
        pausedUntil = Date().addingTimeInterval(min(60 * pow(2, Double(failureCount - 1)), 15 * 60))
        throw Failure()
    }

    /// 読んだ線路・駅を、通っているタイルごとに分けて覚える（問い合わせた四角の中のタイルだけ。外は欠けている）
    private func store(_ response: Response, keys: Set<TileKey>) {
        var fresh = Dictionary(uniqueKeysWithValues: keys.map { ($0, Tile(fetchedAt: Date(), ways: [], stations: [])) })
        for element in response.elements {
            if element.type == "way", let id = element.id, let nodes = element.nodes, let geometry = element.geometry,
               nodes.count == geometry.count, geometry.count >= 2 {
                let way = Tile.Way(id: id, nodes: nodes, lats: geometry.map(\.lat), lons: geometry.map(\.lon))
                // 点と点の間が長い（高架・長い直線）こともあるので、隣の点との間が通るタイルにも入れる
                var touched = Set<TileKey>()
                for (a, b) in zip(geometry, geometry.dropFirst()) {
                    let sw = GeoPoint(latitude: min(a.lat, b.lat), longitude: min(a.lon, b.lon))
                    let ne = GeoPoint(latitude: max(a.lat, b.lat), longitude: max(a.lon, b.lon))
                    touched.formUnion(Self.keys(southWest: sw, northEast: ne))
                }
                for key in touched where fresh[key] != nil { fresh[key]?.ways.append(way) }
            } else if element.type == "node", let id = element.id, let lat = element.lat, let lon = element.lon {
                // 駅の名前（日本語の名前があればそれ）。開発用のログに場所を書くのに使う
                let station = Tile.Station(id: id, lat: lat, lon: lon, name: element.tags?["name:ja"] ?? element.tags?["name"])
                let key = Self.key(GeoPoint(latitude: lat, longitude: lon))
                if fresh[key] != nil { fresh[key]?.stations.append(station) }
            }
        }
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        for (key, tile) in fresh {
            tiles[key] = tile
            if let url = fileURL(key), let data = try? JSONEncoder().encode(tile) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// 覚えているタイル（なければ端末のファイルから読む。古いものは使わない）
    private func tile(at key: TileKey) -> Tile? {
        if let tile = tiles[key] {
            return Date().timeIntervalSince(tile.fetchedAt) < Self.tileLifetime ? tile : nil
        }
        guard let url = fileURL(key), let data = try? Data(contentsOf: url),
              let tile = try? JSONDecoder().decode(Tile.self, from: data),
              Date().timeIntervalSince(tile.fetchedAt) < Self.tileLifetime else { return nil }
        tiles[key] = tile
        return tile
    }

    private func fileURL(_ key: TileKey) -> URL? {
        directory?.appendingPathComponent("v1_\(key.y)_\(key.x).json")
    }

    /// タイルをつないで1つの網にする（タイルの境をまたぐ線路は、それぞれのタイルに入っているので1本にする）
    private static func combine(_ tiles: [Tile]) -> RailNetwork {
        var seenWays = Set<Int64>(), seenStations = Set<Int64>()
        var lines: [RailLine] = []
        var stations: [GeoPoint] = [], names: [String?] = []
        for tile in tiles {
            for way in tile.ways where seenWays.insert(way.id).inserted {
                lines.append(RailLine(nodeIDs: way.nodes,
                                      points: zip(way.lats, way.lons).map { GeoPoint(latitude: $0, longitude: $1) }))
            }
            for station in tile.stations where seenStations.insert(station.id).inserted {
                stations.append(GeoPoint(latitude: station.lat, longitude: station.lon))
                names.append(station.name)
            }
        }
        return RailNetwork(lines: lines, stations: stations, stationNames: names)
    }

    private static func key(_ point: GeoPoint) -> TileKey {
        TileKey(y: Int((point.latitude / tileLat).rounded(.down)), x: Int((point.longitude / tileLon).rounded(.down)))
    }

    private static func keys(southWest: GeoPoint, northEast: GeoPoint) -> [TileKey] {
        let sw = key(southWest), ne = key(northEast)
        return (sw.y...ne.y).flatMap { y in (sw.x...ne.x).map { TileKey(y: y, x: $0) } }
    }

    private struct TileKey: Hashable {
        let y: Int
        let x: Int
    }

    private struct Tile: Codable {
        struct Way: Codable {
            let id: Int64
            let nodes: [Int64]
            let lats: [Double]
            let lons: [Double]
        }
        struct Station: Codable {
            let id: Int64
            let lat: Double
            let lon: Double
            let name: String?
        }
        let fetchedAt: Date
        var ways: [Way]
        var stations: [Station]
    }

    private struct Response: Decodable {
        struct Element: Decodable {
            struct Point: Decodable { let lat: Double; let lon: Double }
            let type: String?
            let id: Int64?
            let nodes: [Int64]?
            let geometry: [Point]?
            /// 駅（node）の位置
            let lat: Double?
            let lon: Double?
            let tags: [String: String]?
        }
        let elements: [Element]
    }
}

enum RailMatchingSettings {
    static let key = "railMatchingEnabled"

    /// 初期値はオン（道沿い補正がオンのときだけ働く）
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
