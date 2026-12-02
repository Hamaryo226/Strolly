import CryptoKit
import Darwin
import Foundation
import SoundWalkCore
import SwiftData

/// 経路の中間地点を、確認済みの更新日時と内容のチェックサムとともに保持する。
struct SpotlightRoutePoints: Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let checksum: Data?
        let point: GeoPoint?
        let revision: Date?
    }

    private var entries: [UUID: Entry] = [:]

    private struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changeSeconds: Int
        let changeNanoseconds: Int

        init?(url: URL) {
            var info = stat()
            let found = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return false }
                return stat(path, &info) == 0
            }
            guard found else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private final class Snapshot {
        let version: FileVersion
        let points: SpotlightRoutePoints

        init(version: FileVersion, points: SpotlightRoutePoints) {
            self.version = version
            self.points = points
        }
    }

    private static let snapshots: NSCache<NSURL, Snapshot> = {
        let cache = NSCache<NSURL, Snapshot>()
        cache.countLimit = 2
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    private final class DecodedPoint {
        let point: GeoPoint?

        init(_ point: GeoPoint?) { self.point = point }
    }

    // 検索をまたいで再利用するのはチェックサムと地点だけ。経路データは保持しない。
    private static let decodedPoints: NSCache<NSData, DecodedPoint> = {
        let cache = NSCache<NSData, DecodedPoint>()
        cache.countLimit = 512
        return cache
    }()

    func matching(_ id: UUID, revision: Date?) -> Entry? {
        guard let revision, let entry = entries[id], entry.revision == revision else { return nil }
        return entry
    }

    mutating func point(for id: UUID, data: Data?, revision: Date?) -> GeoPoint? {
        let checksum = data.map { Data(SHA256.hash(data: $0)) }
        let point = resolvedPoint(for: id, data: data, checksum: checksum)
        let updated = data == nil && revision == nil ? nil : Entry(checksum: checksum, point: point, revision: revision)
        if entries[id] != updated { entries[id] = updated }
        return point
    }

    // 検索では記録とキャッシュを照合し、索引作成側のスナップショットには書き込まない。
    func resolvedPoint(for id: UUID, data: Data) -> GeoPoint? {
        resolvedPoint(for: id, data: data, checksum: Data(SHA256.hash(data: data)))
    }

    private func resolvedPoint(for id: UUID, data: Data?, checksum: Data?) -> GeoPoint? {
        if let entry = entries[id], entry.checksum == checksum {
            return entry.point
        }
        guard let data, let checksum else { return nil }
        let key = checksum as NSData
        if let cached = Self.decodedPoints.object(forKey: key) { return cached.point }
        let point = Self.middle(of: data)
        Self.decodedPoints.setObject(DecodedPoint(point), forKey: key)
        return point
    }

    mutating func retain(_ window: [UUID: Date]) {
        entries = entries.filter { window[$0.key] != nil }
    }

    static func middle(of data: Data?) -> GeoPoint? {
        guard let data, let route = try? JSONDecoder().decode(PlayRoute.self, from: data) else { return nil }
        var index = route.segments.reduce(0) { $0 + $1.points.count } / 2
        for segment in route.segments {
            if index < segment.points.count { return segment.points[index].coordinate }
            index -= segment.points.count
        }
        return nil
    }

    static func load(in container: ModelContainer) -> Self {
        guard let url = file(in: container) else { return Self() }
        let key = url as NSURL
        let version = FileVersion(url: url)
        if let cached = snapshots.object(forKey: key) {
            if cached.version == version { return cached.points }
            snapshots.removeObject(forKey: key)
        }
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([UUID: Entry].self, from: data) else { return Self() }
        let points = Self(entries: entries)
        // 別の読み込みと入れ替えが重なっても、読んだ内容を異なる版のものとして保存しない。
        if let version, version == FileVersion(url: url) {
            snapshots.setObject(Snapshot(version: version, points: points), forKey: key, cost: data.count)
        }
        return points
    }

    func save(in container: ModelContainer) {
        guard let url = Self.file(in: container), let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func file(in container: ModelContainer) -> URL? {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else { return nil }
        return configuration.url.appendingPathExtension("spotlight-route-points-v1.json")
    }
}
