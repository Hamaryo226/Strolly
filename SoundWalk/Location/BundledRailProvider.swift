import Foundation
import SoundWalkCore

/// 線路の網を、アプリに入れた国土数値情報の鉄道データ（`RailJapan.bin`。`scripts/build-rail-data.py` で作る）から読む。
///
/// どこにも問い合わせない（ルートの座標は iPhone の外に出ない）。日本の旅客鉄道・地下鉄・路面電車・モノレールと駅が入っている
/// （車庫・引き込み線は入っていない）。日本の外では線路がないので、道沿いだけで補正する。
/// 線路は約11km四方の升目ごとに引けるようにしてあり、尋ねられた範囲の升目の線路だけを読む。
/// 国土数値情報の線路は、路線ごとの真ん中の1本。区間の端は隣の区間と同じ座標なので、座標を節点の ID にしてつなぐ
/// （つながっていない所は `RailNetwork` が近い線路どうしをつなぐ）。
/// 出典: 国土数値情報（鉄道データ）（国土交通省）を加工して作成（CC BY 4.0）
final class BundledRailProvider: RailNetworkProvider {
    static let shared = BundledRailProvider()

    private static let scale = 100_000.0
    /// 升目の大きさ（度）。`build-rail-data.py` と同じ値
    private static let tileLat = 0.1
    private static let tileLon = 0.125

    private struct TileKey: Hashable {
        let y: Int32
        let x: Int32
    }

    private struct Station {
        let point: GeoPoint
        let name: String?
    }

    struct Failure: Error {}

    private let data: Data
    private let tiles: [TileKey: (start: Int, count: Int)]
    private let idsOffset: Int
    private let lineOffsetsOffset: Int
    private let linesOffset: Int
    private let stations: [Station]

    private init() {
        // 前に OpenStreetMap から読んで覚えていた線路は、もう使わない
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("RailTiles", isDirectory: true))
        }
        guard let url = Bundle.main.url(forResource: "RailJapan", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped),
              data.count > 24, data.prefix(8) == Data("FNRAIL1\0".utf8) else {
            self.data = Data()
            tiles = [:]
            idsOffset = 0
            lineOffsetsOffset = 0
            linesOffset = 0
            stations = []
            return
        }
        self.data = data
        let lineCount = Int(Self.u32(data, 8)), stationCount = Int(Self.u32(data, 12))
        let tileCount = Int(Self.u32(data, 16)), idCount = Int(Self.u32(data, 20))
        var cursor = 24
        var tiles: [TileKey: (start: Int, count: Int)] = [:]
        for _ in 0..<tileCount {
            let key = TileKey(y: Self.i32(data, cursor), x: Self.i32(data, cursor + 4))
            tiles[key] = (Int(Self.u32(data, cursor + 8)), Int(Self.u32(data, cursor + 12)))
            cursor += 16
        }
        self.tiles = tiles
        idsOffset = cursor
        cursor += idCount * 4
        lineOffsetsOffset = cursor
        cursor += (lineCount + 1) * 4
        let stationsOffset = cursor
        let namesOffset = stationsOffset + stationCount * 12
        var stations: [Station] = []
        stations.reserveCapacity(stationCount)
        var namesEnd = namesOffset
        for i in 0..<stationCount {
            let row = stationsOffset + i * 12
            let start = namesOffset + Int(Self.u32(data, row + 8))
            var end = start
            while end < data.count, data[data.startIndex + end] != 0 { end += 1 }
            let name = String(decoding: data[(data.startIndex + start)..<(data.startIndex + end)], as: UTF8.self)
            stations.append(Station(point: GeoPoint(latitude: Double(Self.i32(data, row)) / Self.scale,
                                                    longitude: Double(Self.i32(data, row + 4)) / Self.scale),
                                    name: name.isEmpty ? nil : name))
            namesEnd = max(namesEnd, end + 1)
        }
        self.stations = stations
        linesOffset = namesEnd
    }

    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork {
        try Task.checkCancellation()
        // 広すぎる範囲は読まない（長距離の移動。線路が多すぎて、合わせるのに時間がかかる）
        guard southWest.distance(to: northEast) <= 60_000, !data.isEmpty else { throw Failure() }
        let y0 = Int32((southWest.latitude / Self.tileLat).rounded(.down))
        let y1 = Int32((northEast.latitude / Self.tileLat).rounded(.down))
        let x0 = Int32((southWest.longitude / Self.tileLon).rounded(.down))
        let x1 = Int32((northEast.longitude / Self.tileLon).rounded(.down))
        var lineIDs = Set<Int>()
        for y in y0...y1 {
            try Task.checkCancellation()
            for x in x0...x1 {
                guard let tile = tiles[TileKey(y: y, x: x)] else { continue }
                for i in 0..<tile.count { lineIDs.insert(Int(Self.u32(data, idsOffset + (tile.start + i) * 4))) }
            }
        }
        let lines = try lineIDs.sorted().map { id in
            try Task.checkCancellation()
            return line(at: id)
        }
        // 駅は、読んだ升目の中にあるもの
        let south = Double(y0) * Self.tileLat, north = Double(y1 + 1) * Self.tileLat
        let west = Double(x0) * Self.tileLon, east = Double(x1 + 1) * Self.tileLon
        let inside = stations.filter {
            $0.point.latitude >= south && $0.point.latitude < north && $0.point.longitude >= west && $0.point.longitude < east
        }
        return RailNetwork(lines: lines, stations: inside.map(\.point), stationNames: inside.map(\.name))
    }

    /// 線路1本。点の数のあとに、前の点との差（zigzag の varint）が緯度・経度の順に並ぶ
    private func line(at index: Int) -> RailLine {
        var cursor = linesOffset + Int(Self.u32(data, lineOffsetsOffset + index * 4))
        let count = readVarint(&cursor)
        var lat = 0, lon = 0
        var ids: [Int64] = [], points: [GeoPoint] = []
        ids.reserveCapacity(count)
        points.reserveCapacity(count)
        for _ in 0..<count {
            lat += Self.unzigzag(readVarint(&cursor))
            lon += Self.unzigzag(readVarint(&cursor))
            // 同じ座標の点は同じ節点（区間の端どうし・分岐でつながる）
            ids.append(Int64(lat) << 32 | Int64(UInt32(truncatingIfNeeded: lon)))
            points.append(GeoPoint(latitude: Double(lat) / Self.scale, longitude: Double(lon) / Self.scale))
        }
        return RailLine(nodeIDs: ids, points: points)
    }

    private func readVarint(_ cursor: inout Int) -> Int {
        var value = 0, shift = 0
        while true {
            let byte = data[data.startIndex + cursor]
            cursor += 1
            value |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
    }

    private static func unzigzag(_ n: Int) -> Int { (n >> 1) ^ -(n & 1) }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func i32(_ data: Data, _ offset: Int) -> Int32 {
        Int32(bitPattern: u32(data, offset))
    }
}

enum RailMatchingSettings {
    static let key = "railMatchingEnabled"

    /// 初期値はオン（道沿い補正がオンのときだけ働く）
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
