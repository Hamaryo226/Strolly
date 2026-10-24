import CoreLocation
import Foundation
import MapKit
import MusicKit

/// Apple Music の街のチャート（「トップ25：東京」など。その街でよく聴かれている25曲を毎日更新する、Apple Music だけのもの）。
///
/// チャートは MusicKit の `MusicCatalogChartsRequest`（`.cityTop`）で、そのストアフロントの街の分が返る。
/// どの街のものかはプレイリストの名前にしか書かれていないので、名前から街の名前を取り出して地図で位置を調べ
/// （一度調べた位置は覚えておく）、今いる所からいちばん近い街を先頭に並べる。今いる所は、iOS が最後に取った位置を使う
/// （このために位置を取り直さない）
extension AppleMusicCatalog {
    /// 今いる街のチャートと見なす距離（km）
    private static let nearbyCityKm: Double = 150

    /// 街のチャートの段（近い街から。いちばん近い街が近ければ「いまいる街」と書く）。読めなければ nil
    func cityChartSection() async -> MusicHomeSection? {
        guard Self.isAuthorized else { return nil }
        let charts = await cityChartPlaylists()
        guard !charts.isEmpty else { return nil }
        for playlist in charts { playlists[playlist.id.rawValue] = playlist }

        var items = charts.map { playlist in
            MusicShelfItem(id: playlist.id.rawValue, kind: .playlist, title: playlist.name,
                           subtitle: "街のチャート", artwork: playlist.artwork)
        }
        var title = "街のチャート"
        if let here = CLLocationManager().location {
            var distances: [String: Double] = [:]
            for playlist in charts {
                guard let city = Self.cityName(in: playlist.name), let point = await Self.cityLocation(city) else { continue }
                distances[playlist.id.rawValue] = here.distance(from: point) / 1000
            }
            items.sort { (distances[$0.id] ?? .infinity) < (distances[$1.id] ?? .infinity) }
            if let first = items.first, let km = distances[first.id], km <= Self.nearbyCityKm {
                items[0] = MusicShelfItem(id: first.id, kind: .playlist, title: first.title,
                                          subtitle: "いまいる街", artwork: first.artwork)
                title = "いまいる街のチャート"
            }
        }
        return MusicHomeSection(id: "city-charts", title: title, items: items)
    }

    /// そのストアフロントの街のチャートのプレイリスト（1日1回読み直せば足りるので、読んだものを覚えておく）
    private func cityChartPlaylists() async -> [Playlist] {
        if let cached = Self.cityChartCache, Date().timeIntervalSince(cached.at) < 6 * 3600 { return cached.playlists }
        var all: [Playlist] = []
        for offset in stride(from: 0, to: 200, by: 50) {
            var request = MusicCatalogChartsRequest(kinds: [.cityTop], types: [Playlist.self])
            request.limit = 50
            request.offset = offset
            guard let response = try? await request.response() else { break }
            let page = response.playlistCharts.filter { $0.kind == .cityTop }.flatMap(\.items)
            all += page
            if page.count < 50 { break }
        }
        if !all.isEmpty { Self.cityChartCache = (Date(), all) }
        return all
    }

    @MainActor private static var cityChartCache: (at: Date, playlists: [Playlist])?

    /// プレイリストの名前から街の名前を取り出す（「トップ25：東京」「Top 25: Osaka, Japan」→ 東京・Osaka, Japan）
    static func cityName(in title: String) -> String? {
        guard let range = title.range(of: #"[:：]\s*"#, options: .regularExpression) else { return nil }
        let city = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return city.isEmpty ? nil : city
    }

    /// 街の位置（調べたものは端末に覚えておく。街は動かない）
    private static func cityLocation(_ city: String) async -> CLLocation? {
        let key = "cityChartLocation." + city
        if let saved = UserDefaults.standard.array(forKey: key) as? [Double], saved.count == 2 {
            return CLLocation(latitude: saved[0], longitude: saved[1])
        }
        let found: CLLocation?
        if #available(iOS 26.0, *) {
            found = try? await MKGeocodingRequest(addressString: city)?.mapItems.first?.location
        } else {
            found = try? await CLGeocoder().geocodeAddressString(city).first?.location
        }
        if let found {
            UserDefaults.standard.set([found.coordinate.latitude, found.coordinate.longitude], forKey: key)
        }
        return found
    }
}
