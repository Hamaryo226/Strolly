import Foundation
import SoundWalkCore

/// 線路の網を OpenStreetMap から読む（Overpass API。無料の公開API）。
///
/// 電車らしい区間があったルートだけ、その範囲（少し広げた四角）の座標を送って線路を読む（設定画面で説明している）。
/// 普通の鉄道・地下鉄・ライトレール・モノレール・路面電車を読む。車庫（yard）と引き込み線（spur）は読まない
/// （客の乗る電車は走らない。乗り降りの駅の近くにある車庫の線路に合わせてしまうことがある）。
/// 駅（railway=station / halt）の位置も一緒に読む（駅から駅への移動を電車の候補にする）。同じ範囲は覚えておく。
/// 公開のサーバーに負担をかけないよう、問い合わせは少し間を空ける
actor OverpassRailProvider: RailNetworkProvider {
    /// 公開のサーバーは混むことが多いので、順に試す
    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ].compactMap(URL.init(string:))
    private var cache: [String: RailNetwork] = [:]
    /// どこも混んでいたら、しばらく問い合わせない（そのあいだは道沿いだけで補正し、あとで見分け直す）
    private var pausedUntil = Date.distantPast
    private let pauseAfterFailure: TimeInterval = 15 * 60
    /// 問い合わせの間隔（前の問い合わせからこれだけ空ける）
    private let minInterval: TimeInterval = 1.5
    private var lastRequestAt = Date.distantPast
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 40
        config.httpAdditionalHeaders = ["User-Agent": "SoundWalk/1.0 (iOS)"]
        return URLSession(configuration: config)
    }()

    struct Failure: Error {}

    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork {
        // 広すぎる範囲は読まない（長距離の移動。読むのに時間がかかり、公開APIに負担をかける）
        guard southWest.distance(to: northEast) <= 60_000 else { throw Failure() }
        let bbox = [southWest.latitude, southWest.longitude, northEast.latitude, northEast.longitude]
            .map { String(format: "%.4f", $0) }.joined(separator: ",")
        if let cached = cache[bbox] { return cached }

        let query = """
        [out:json][timeout:30];
        (
          way["railway"~"^(rail|subway|light_rail|monorail|narrow_gauge|tram)$"]["service"!~"^(yard|spur)$"](\(bbox));
          node["railway"~"^(station|halt)$"](\(bbox));
        );
        out body geom;
        """
        guard Date() >= pausedUntil else { throw Failure() }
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
            let lines = decoded.elements.compactMap { way -> RailLine? in
                guard way.type == "way", let nodes = way.nodes, let geometry = way.geometry,
                      nodes.count == geometry.count else { return nil }
                return RailLine(nodeIDs: nodes, points: geometry.map { GeoPoint(latitude: $0.lat, longitude: $0.lon) })
            }
            let stations = decoded.elements.compactMap { node -> GeoPoint? in
                guard node.type == "node", let lat = node.lat, let lon = node.lon else { return nil }
                return GeoPoint(latitude: lat, longitude: lon)
            }
            let network = RailNetwork(lines: lines, stations: stations)
            cache[bbox] = network
            return network
        }
        pausedUntil = Date().addingTimeInterval(pauseAfterFailure)
        throw Failure()
    }

    private struct Response: Decodable {
        struct Element: Decodable {
            struct Point: Decodable { let lat: Double; let lon: Double }
            let type: String?
            let nodes: [Int64]?
            let geometry: [Point]?
            /// 駅（node）の位置
            let lat: Double?
            let lon: Double?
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
