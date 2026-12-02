import CoreLocation
import Foundation
import MapKit
import MusicKit

/// Apple Music の街のチャート（「トップ25：東京」など。その街でよく聴かれている25曲を毎日更新する、Apple Music だけのもの）。
///
/// チャートは MusicKit の `MusicCatalogChartsRequest`（`.cityTop`）で、そのストアフロントの街の分が返る。
/// プレイリストを先に出し、棚が見えてから、iOS が最後に取った位置を使って近い街を並べる。
extension AppleMusicCatalog {
    private static let cityChartTitle = "街のチャート"
    private static let nearbyCitySubtitle = "いまいる街"
    private static let nearbyCityMeters: CLLocationDistance = 150_000

    func cityChartSection() async -> MusicHomeSection? {
        guard Self.isAuthorized else { return nil }
        return try? await Self.cityChartRequests.value(for: MusicHomeSection.cityChartsID) { [self] in
            let charts = await cityChartPlaylists()
            guard !Task.isCancelled, !charts.isEmpty else { return nil }
            var seen: Set<String> = []
            let items = charts.compactMap { playlist -> MusicShelfItem? in
                let key = PlaylistKey(id: playlist.id.rawValue, inLibrary: false)
                guard seen.insert(key.id).inserted else { return nil }
                playlists.insert(playlist, for: key, cost: max(1, playlist.tracks?.count ?? 0))
                return MusicShelfItem(id: key.id, kind: .playlist, title: playlist.name,
                                      subtitle: Self.cityChartTitle, artwork: playlist.artwork)
            }
            return MusicHomeSection(id: MusicHomeSection.cityChartsID, title: Self.cityChartTitle, items: items)
        }
    }

    func rankCityChart(_ section: MusicHomeSection, onAvailable: (MusicHomeSection) -> Void) async {
        guard !Task.isCancelled else { return }
        let here = Self.cityChartOrigin()
        let cities = section.items.map { Self.cityName(in: $0.title) }
        let names = Array(Set(cities.compactMap { $0 })).sorted()
        let known = here == nil ? [:] : Self.savedCityLocations(names)
        onAvailable(Self.rankedCityChart(section, cities: cities, origin: here, locations: known))
        guard let here, known.count < names.count else { return }

        // 見ている画面が切り替わっても、同じ街一覧を待つ画面の間では位置の取得を共有する。
        guard let locations = try? await Self.cityLocationRequests.value(for: names, load: {
            try await Self.resolveCityLocations(names)
        }), !Task.isCancelled else { return }
        onAvailable(Self.rankedCityChart(section, cities: cities, origin: here, locations: locations))
    }

    private static func rankedCityChart(_ section: MusicHomeSection, cities: [String?], origin: CLLocation?,
                                        locations: [String: CLLocation]) -> MusicHomeSection {
        if locations.isEmpty && section.title == cityChartTitle { return section }
        let ordered = section.items.enumerated().map { index, item in
            let point = cities[index].flatMap { locations[$0] }
            let distance = origin.flatMap { here in point.map { here.distance(from: $0) } } ?? .infinity
            return (index: index, item: item, distance: distance)
        }.sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }
        let hasNearbyCity = ordered.first.map { $0.distance <= nearbyCityMeters } ?? false
        let items = ordered.enumerated().map { index, row in
            var item = row.item
            item.subtitle = hasNearbyCity && index == 0 ? nearbyCitySubtitle : cityChartTitle
            return item
        }
        return MusicHomeSection(id: section.id, title: hasNearbyCity ? "いまいる街のチャート" : cityChartTitle,
                                items: items, style: section.style)
    }

    /// そのストアフロントの街のチャートのプレイリスト（1日1回読み直せば足りるので、読んだものを覚えておく）
    private func cityChartPlaylists() async -> [Playlist] {
        if let cached = Self.cityChartCache, Date().timeIntervalSince(cached.at) < 6 * 3600 { return cached.playlists }
        var all: [Playlist] = []
        for offset in stride(from: 0, to: 200, by: 50) {
            guard !Task.isCancelled else { return [] }
            var request = MusicCatalogChartsRequest(kinds: [.cityTop], types: [Playlist.self])
            request.limit = 50
            request.offset = offset
            guard let response = try? await request.response() else { break }
            let page = response.playlistCharts.filter { $0.kind == .cityTop }.flatMap(\.items)
            all += page
            if page.count < 50 { break }
        }
        if !Task.isCancelled, !all.isEmpty { Self.cityChartCache = (Date(), all) }
        return all
    }

    @MainActor private static var cityChartCache: (at: Date, playlists: [Playlist])?
    private static let cityChartRequests = SharedMusicRequests<String, MusicHomeSection?>()
    private static let cityLocationRequests = SharedMusicRequests<[String], [String: CLLocation]>()

    /// プレイリストの名前から街の名前を取り出す（「トップ25：東京」「Top 25: Osaka, Japan」→ 東京・Osaka, Japan）
    private static func cityName(in title: String) -> String? {
        guard let separator = title.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let city = title[title.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return city.isEmpty ? nil : city
    }

    private static func cityChartOrigin() -> CLLocation? {
        #if DEBUG
        if MusicWorkspaceDemo.showsCityCharts { return MusicWorkspaceDemo.cityChartOrigin }
        #endif
        return CLLocationManager().location
    }

    private static func savedCityLocations(_ names: [String]) -> [String: CLLocation] {
        #if DEBUG
        if MusicWorkspaceDemo.showsCityCharts { return MusicWorkspaceDemo.savedCityChartLocations }
        #endif
        var locations: [String: CLLocation] = [:]
        for name in names {
            guard let saved = UserDefaults.standard.array(forKey: "cityChartLocation." + name) as? [Double],
                  saved.count == 2, CLLocationCoordinate2DIsValid(.init(latitude: saved[0], longitude: saved[1])) else { continue }
            locations[name] = CLLocation(latitude: saved[0], longitude: saved[1])
        }
        return locations
    }

    private static func resolveCityLocations(_ names: [String]) async throws -> [String: CLLocation] {
        var locations = savedCityLocations(names)
        for name in names where locations[name] == nil {
            try Task.checkCancellation()
            do {
                if let found = try await geocodeCity(name) {
                    try Task.checkCancellation()
                    locations[name] = found
                    #if DEBUG
                    if MusicWorkspaceDemo.showsCityCharts { continue }
                    #endif
                    UserDefaults.standard.set([found.coordinate.latitude, found.coordinate.longitude], forKey: "cityChartLocation." + name)
                }
            } catch {
                try Task.checkCancellation()
                if (error as? MKError)?.code == .loadingThrottled || (error as? CLError)?.code == .network { break }
            }
        }
        return locations
    }

    private static func geocodeCity(_ name: String) async throws -> CLLocation? {
        #if DEBUG
        if MusicWorkspaceDemo.showsCityCharts { return try await MusicWorkspaceDemo.geocodeCityChart(name) }
        #endif
        if #available(iOS 26.0, *) {
            guard let request = MKGeocodingRequest(addressString: name) else { return nil }
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await request.mapItems.first?.location
            } onCancel: {
                Task { @MainActor in request.cancel() }
            }
        } else {
            let geocoder = CLGeocoder()
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await geocoder.geocodeAddressString(name).first?.location
            } onCancel: {
                Task { @MainActor in geocoder.cancelGeocode() }
            }
        }
    }
}
