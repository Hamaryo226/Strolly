import MapKit
import SoundWalkCore
import SwiftData

/// Reads route payloads in batches and reuses only their compact display geometry.
final class MapRouteCache: @unchecked Sendable {
    struct Geometry: Sendable {
        let lines: [MapRouteStrokeGeometry]
        let start: GeoPoint?
        let middle: GeoPoint?
        let bounds: (southWest: GeoPoint, northEast: GeoPoint)?
        let hasMovement: Bool

        init(route: PlayRoute, record: MapPlayRecord) throws {
            lines = try route.segments.map { segment in
                try Task.checkCancellation()
                let simplified = try LineSimplifier.simplify(segment.points.map(\.coordinate), toleranceMeters: 1.5) {
                    try Task.checkCancellation()
                }
                return MapRouteStrokeGeometry(coordinates: simplified.map(\.clCoordinate))
            }
            start = route.startPoint
            middle = route.coordinate(atSongMs: record.durationMs / 2)
            if case let .area(southWest, northEast) = record.indexedBounds {
                bounds = (southWest, northEast)
            } else {
                bounds = route.bounds
            }
            hasMovement = route.distanceMeters >= 1
        }
    }

    private final class Entry {
        let version: Date?
        let durationMs: Int
        let geometry: Geometry?

        init(record: MapPlayRecord, geometry: Geometry?) {
            version = record.routeVersion
            durationMs = record.durationMs
            self.geometry = geometry
        }
    }

    private struct BoundsUpdate: Sendable {
        let id: UUID
        let version: Date?
        let bounds: (southWest: GeoPoint, northEast: GeoPoint)?
    }

    private static let boundsWriter = DispatchQueue(label: "soundwalk.route-bounds", qos: .utility)

    private let entries: NSCache<NSUUID, Entry> = {
        let cache = NSCache<NSUUID, Entry>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private func entry(for record: MapPlayRecord) -> Entry? {
        guard let entry = entries.object(forKey: record.playID as NSUUID),
              entry.version == record.routeVersion, entry.durationMs == record.durationMs else { return nil }
        return entry
    }

    func indexedBounds(for record: MapPlayRecord) -> MapPlayRecord.RouteBounds? {
        if let bounds = record.indexedBounds { return bounds }
        guard let cached = entry(for: record) else { return nil }
        guard let bounds = cached.geometry?.bounds else { return .noRoute }
        return .area(southWest: bounds.southWest, northEast: bounds.northEast)
    }

    /// カメラの調整には保存済みの範囲を使う。未計算の曲だけルートから範囲を求める。
    func cameraBounds(for records: [MapPlayRecord], in container: ModelContainer) throws -> [(southWest: GeoPoint, northEast: GeoPoint)] {
        var bounds: [(southWest: GeoPoint, northEast: GeoPoint)?] = []
        bounds.reserveCapacity(records.count)
        var missing: [MapPlayRecord] = []
        var missingOffsets: [Int] = []
        for record in records {
            try Task.checkCancellation()
            switch indexedBounds(for: record) {
            case let .area(southWest, northEast):
                bounds.append((southWest, northEast))
            case .noRoute:
                break
            case nil:
                missing.append(record)
                missingOffsets.append(bounds.count)
                bounds.append(nil)
            }
        }
        if !missing.isEmpty {
            try forEach(missing, in: container) { index, _, geometry in
                bounds[missingOffsets[index]] = geometry.bounds
            }
        }
        return bounds.compactMap { $0 }
    }

    /// Call from a background task. Neither the current batch of JSON nor decoded routes escape the scan.
    func forEach(_ records: [MapPlayRecord], in container: ModelContainer,
                 visit: (Int, MapPlayRecord, Geometry) throws -> Void) throws {
        let context = ModelContext(container)
        let decoder = JSONDecoder()
        let batchSize = 128
        var pendingBounds: [BoundsUpdate] = []
        defer {
            if !pendingBounds.isEmpty {
                Self.boundsWriter.async { [pendingBounds] in
                    Self.saveBounds(pendingBounds, in: container)
                }
            }
        }
        for start in stride(from: 0, to: records.count, by: batchSize) {
            try Task.checkCancellation()
            try autoreleasepool {
                let range = start..<min(start + batchSize, records.count)
                let cached = range.map { entry(for: records[$0]) }
                let missing = zip(range, cached).compactMap { index, entry -> UUID? in
                    let record = records[index]
                    if case .noRoute = record.indexedBounds { return nil }
                    return entry == nil ? record.playID : nil
                }
                let models = try Self.routeRecords(missing, in: context)
                let byID = Dictionary(models.map { ($0.playID, $0) }, uniquingKeysWith: { first, _ in first })
                for (index, saved) in zip(range, cached) {
                    try Task.checkCancellation()
                    let record = records[index]
                    if let saved {
                        if let geometry = saved.geometry { try visit(index, record, geometry) }
                    } else if let model = byID[record.playID], (model.roadMatchedAt ?? model.processedAt) == record.routeVersion {
                        let geometry = try Self.decode(model.routeData, using: decoder).map { try Geometry(route: $0, record: record) }
                        if model.routeBoundsSource != model.routeBoundsRevision {
                            pendingBounds.append(BoundsUpdate(id: record.playID, version: record.routeVersion, bounds: geometry?.bounds))
                        }
                        let pointCount = geometry?.lines.reduce(0) { $0 + $1.coordinates.count } ?? 0
                        let lineCount = geometry?.lines.count ?? 0
                        entries.setObject(Entry(record: record, geometry: geometry), forKey: record.playID as NSUUID,
                                          cost: 192 + lineCount * 48 + pointCount * MemoryLayout<CLLocationCoordinate2D>.stride)
                        if let geometry { try visit(index, record, geometry) }
                    }
                }
            }
        }
    }

    /// レンダリング・検索の結果を待たせず、現在のルートに対応する範囲だけを追記する。
    private static func saveBounds(_ updates: [BoundsUpdate], in container: ModelContainer) {
        let batchSize = 256
        for start in stride(from: 0, to: updates.count, by: batchSize) {
            autoreleasepool {
                let batch = updates[start..<min(start + batchSize, updates.count)]
                let byID = Dictionary(batch.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let ids = Array(byID.keys)
                let context = ModelContext(container)
                guard let models = try? TrackPlayRecord.processedRecords(withIDs: ids,
                    fetching: [\.playID, \.roadMatchedAt, \.processedAt, \.routeBoundsSource], in: context) else { return }
                for model in models {
                    guard let update = byID[model.playID], (model.roadMatchedAt ?? model.processedAt) == update.version,
                          model.routeBoundsSource != model.routeBoundsRevision else { continue }
                    model.storeRouteBounds(update.bounds)
                }
                if context.hasChanges { try? context.save() }
            }
        }
    }

    static func loadDetail(id: UUID, version: Date?, in container: ModelContainer) throws -> PlayRoute? {
        let context = ModelContext(container)
        guard let model = try routeRecords([id], in: context).first,
              (model.roadMatchedAt ?? model.processedAt) == version else { return nil }
        return decode(model.routeData, using: JSONDecoder())
    }

    private static func routeRecords(_ ids: [UUID], in context: ModelContext) throws -> [TrackPlayRecord] {
        try TrackPlayRecord.processedRecords(withIDs: ids,
            fetching: [\.playID, \.routeData, \.roadMatchedAt, \.processedAt, \.routeBoundsSource], in: context)
    }

    private static func decode(_ data: Data?, using decoder: JSONDecoder) -> PlayRoute? {
        guard let data, let route = try? decoder.decode(PlayRoute.self, from: data),
              !route.segments.isEmpty, route.segments.allSatisfy({ !$0.points.isEmpty }) else { return nil }
        return route
    }
}
