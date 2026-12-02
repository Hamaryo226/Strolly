import Foundation

/// MusicKitから独立した選曲規則。曲名違い・別版の重複、偏り、発売日の境界をここで扱う。
public enum MusicRecommendationRanker {
    public struct Candidate: Sendable {
        public var id: String
        public var title: String
        public var artist: String
        public var genres: [String]
        public var releaseDate: Date?
        public var affinity: Double
        public var known: Bool
        public var recentlyPlayed: Bool
        public var disliked: Bool
        public var playable: Bool
        public var recordingID: String?
        public init(id: String, title: String, artist: String, genres: [String] = [], releaseDate: Date? = nil,
                    affinity: Double = 0, known: Bool = false, recentlyPlayed: Bool = false,
                    disliked: Bool = false, playable: Bool = true, recordingID: String? = nil) {
            self.id = id; self.title = title; self.artist = artist; self.genres = genres
            self.releaseDate = releaseDate; self.affinity = affinity; self.known = known
            self.recentlyPlayed = recentlyPlayed; self.disliked = disliked; self.playable = playable
            self.recordingID = recordingID
        }
        public var identity: String {
            if let recordingID, !recordingID.isEmpty { return recordingID.uppercased() }
            return MusicTextMatching.normalized(title) + "|" + MusicTextMatching.normalized(artist)
        }
    }
    public enum Mode: Sendable { case mix, discovery, newReleases, rediscovery }

    private struct PreparedCandidate: Sendable {
        let candidate: Candidate
        let identity: String
        let artist: Int
        let genres: [Int]
        let isNew: Bool
        let isKnownRecording: Bool
        let baseScore: Double

        init(_ candidate: Candidate, identity: String, artist: Int, genres: [Int],
             isNew: Bool, isKnownRecording: Bool, seed: UInt64) {
            self.candidate = candidate
            self.identity = identity
            self.artist = artist
            self.genres = genres
            self.isNew = isNew
            self.isKnownRecording = isKnownRecording
            // 安定した日ごとのゆらぎ。人気順の固定化を避け、同点でも入力順に依存しない。
            var hash = seed ^ 14695981039346656037
            for byte in candidate.id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
            baseScore = min(candidate.affinity, 20) + Double(hash % 1000) / 250 + (isNew ? 1.5 : 0)
        }

        func score(artistCount: Int, genreCounts: [Int], addsDiscoveryBonus: Bool) -> Double {
            var crowding = 0
            for genre in genres { crowding = max(crowding, genreCounts[genre]) }
            let discoveryBonus: Double = addsDiscoveryBonus && !candidate.known ? 2 : 0
            return baseScore - Double(artistCount) * 6 - Double(crowding) * 2 + discoveryBonus
        }
    }

    /// 同じ候補で複数の棚を選ぶとき、曲の同一性・表記・基礎点を一度だけ計算する。
    public struct CandidatePool: Sendable {
        private let entries: [PreparedCandidate]
        private let artistCount: Int
        private let genreCount: Int

        public init(_ candidates: [Candidate], now: Date = Date(), seed: UInt64) {
            self.init(candidates, now: now, seed: seed, only: nil, excluding: [])
        }

        fileprivate init(_ candidates: [Candidate], now: Date, seed: UInt64, only mode: Mode?, excluding: Set<String>) {
            let cutoff = now.addingTimeInterval(-90 * 86400)
            let usesKnownRecordings = mode != .mix && mode != .newReleases
            var known = Set<String>()
            var blocked = excluding
            var identified: [(index: Int, identity: String, isNew: Bool)] = []
            for (index, item) in candidates.enumerated() {
                let rejectsRecording = item.disliked || item.recentlyPlayed
                let savesRecording = usesKnownRecordings && item.known
                let isNew = item.releaseDate.map { $0 >= cutoff && $0 <= now } ?? false
                let canSelect = item.playable && !rejectsRecording && (mode != .newReleases || isNew)
                // 別版の除外情報は、日付や再生可否で候補外になった曲からも引き継ぐ。
                guard rejectsRecording || savesRecording || canSelect else { continue }
                let identity = item.identity
                if savesRecording { known.insert(identity) }
                if rejectsRecording { blocked.insert(identity) }
                if canSelect { identified.append((index, identity, isNew)) }
            }

            var artists: [String: Int] = [:], genres: [String: Int] = [:]
            entries = identified.compactMap { index, identity, isNew in
                guard !blocked.contains(identity) else { return nil }
                let isKnownRecording = usesKnownRecordings && known.contains(identity)
                if let mode, !Self.includes(mode, isNew: isNew, isKnown: isKnownRecording) { return nil }

                let item = candidates[index]
                let artist = Self.index(for: MusicTextMatching.normalized(item.artist), in: &artists)
                let genreIndices = item.genres.compactMap { raw -> Int? in
                    let genre = MusicTextMatching.normalized(raw)
                    guard !genre.isEmpty, genre != "music", genre != "ミュージック" else { return nil }
                    return Self.index(for: genre, in: &genres)
                }
                return PreparedCandidate(item, identity: identity, artist: artist, genres: genreIndices,
                                         isNew: isNew, isKnownRecording: isKnownRecording, seed: seed)
            }
            artistCount = artists.count
            genreCount = genres.count
        }

        public func select(mode: Mode, limit: Int = 12, excluding: Set<String> = []) -> [Candidate] {
            guard limit > 0 else { return [] }
            let eligible = entries.indices.filter { index in
                let item = entries[index]
                return Self.includes(mode, isNew: item.isNew, isKnown: item.isKnownRecording)
            }
            var seenIDs = Set<String>()
            var seenRecordings = excluding
            var artists = [Int](repeating: 0, count: artistCount)
            var genres = [Int](repeating: 0, count: genreCount)
            var selected: [Candidate] = []
            while selected.count < limit {
                var best: (index: Int, score: Double)?
                for index in eligible {
                    let item = entries[index]
                    let artistCount = artists[item.artist]
                    guard artistCount < 2, !seenIDs.contains(item.candidate.id), !seenRecordings.contains(item.identity) else { continue }
                    let score = item.score(artistCount: artistCount, genreCounts: genres, addsDiscoveryBonus: mode == .mix)
                    if let best {
                        let precedesBest = score == best.score && item.candidate.id < entries[best.index].candidate.id
                        guard score > best.score || precedesBest else { continue }
                    }
                    best = (index, score)
                }
                guard let best else { break }
                let item = entries[best.index]
                selected.append(item.candidate)
                seenIDs.insert(item.candidate.id)
                seenRecordings.insert(item.identity)
                artists[item.artist] += 1
                for genre in item.genres { genres[genre] += 1 }
            }
            return selected
        }

        private static func index(for value: String, in indices: inout [String: Int]) -> Int {
            if let existing = indices[value] { return existing }
            let index = indices.count
            indices[value] = index
            return index
        }

        private static func includes(_ mode: Mode, isNew: Bool, isKnown: Bool) -> Bool {
            switch mode {
            case .mix: return true
            case .discovery: return !isKnown
            case .newReleases: return isNew
            case .rediscovery: return isKnown
            }
        }
    }

    public static func select(_ candidates: [Candidate], mode: Mode, now: Date = Date(),
                              seed: UInt64, limit: Int = 12, excluding: Set<String> = []) -> [Candidate] {
        guard limit > 0 else { return [] }
        return CandidatePool(candidates, now: now, seed: seed, only: mode, excluding: excluding).select(mode: mode, limit: limit)
    }
}

/// Heavy Rotation / Replayの入れ子のviewsとrelationshipsから実際のカタログIDだけを読む。
public enum MusicHistoryResources {
    public struct Reference: Hashable, Sendable {
        public let type: String
        public let id: String
    }
    /// ライブラリ版とカタログ版の曲名が違っても、履歴を同じ曲に結び付ける。
    public static func catalogSongAliases(in data: Data) -> [String: String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resources = json["data"] as? [[String: Any]] else { return [:] }
        var aliases: [String: String] = [:]
        for resource in resources {
            guard resource["type"] as? String == "library-songs", let id = resource["id"] as? String else { continue }
            let relationships = resource["relationships"] as? [String: Any]
            let catalog = relationships?["catalog"] as? [String: Any]
            let items = catalog?["data"] as? [[String: Any]]
            let attributes = resource["attributes"] as? [String: Any]
            let parameters = attributes?["playParams"] as? [String: Any]
            if let catalogID = items?.first(where: { $0["type"] as? String == "songs" })?["id"] as? String ?? parameters?["catalogId"] as? String {
                aliases[id] = catalogID
            }
        }
        return aliases
    }
    public static func references(in data: Data) -> [Reference] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var result: [Reference] = [], seen = Set<Reference>()
        visit(json)
        return result
        func visit(_ node: Any) {
            if let list = node as? [Any] { for value in list { visit(value) }; return }
            guard let object = node as? [String: Any] else { return }
            if let type = object["type"] as? String, ["songs", "albums", "artists", "playlists"].contains(type),
               let id = object["id"] as? String, !id.isEmpty {
                let ref = Reference(type: type, id: id)
                if seen.insert(ref).inserted { result.append(ref) }
            }
            for key in ["data", "views", "relationships", "included"] {
                if let value = object[key] {
                    if let dictionary = value as? [String: Any], key == "views" || key == "relationships" {
                        for key in dictionary.keys.sorted() { if let child = dictionary[key] { visit(child) } }
                    } else { visit(value) }
                }
            }
        }
    }
}
