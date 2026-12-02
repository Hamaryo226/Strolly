import CryptoKit
import Foundation

/// Spotlight に送った内容を比較する。起動をまたぐ値は Spotlight のクライアント状態に保存する。
struct SpotlightIndexState: Sendable {
    struct Song: Encodable {
        let title: String
        let artist: String
        let heardAt: Date
        let place: String?
        let artworkURL: URL?
    }

    private var signatures: [String: Data] = [:]

    mutating func update(_ song: Song, id: UUID, locale: Locale = .current, timeZone: TimeZone = .current) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: Data("\(locale.identifier)\0\(timeZone.identifier)\0".utf8))
        hash.update(data: try encoder.encode(song))
        let signature = Data(hash.finalize())
        return signatures.updateValue(signature, forKey: id.uuidString) != signature
    }

    mutating func retain(_ window: [UUID: Date]) {
        let ids = Set(window.keys.map(\.uuidString))
        signatures = signatures.filter { ids.contains($0.key) }
    }

    static func refreshPeriod(at date: Date = .now) -> Int {
        // Spotlight の項目に設定した有効期限より短い間隔で更新する。
        Int(floor(date.timeIntervalSinceReferenceDate / (7 * 86_400)))
    }

    func token(period: Int) -> Data {
        var hash = SHA256()
        hash.update(data: Data("strolly-recorded-songs-v1\0\(period)\0".utf8))
        for id in signatures.keys.sorted() {
            guard let signature = signatures[id] else { continue }
            hash.update(data: Data(id.utf8))
            hash.update(data: signature)
        }
        return Data(hash.finalize())
    }
}
