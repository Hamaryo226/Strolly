import Foundation

/// 非公開カタログ応答のうち、表示に必要な部分だけを読む。認証や表示には依存しない。
public struct AppleMusicPayload: Decodable, Sendable {
    public struct Resource: Decodable, Sendable {
        public let id: String?
        public let type: String?
        public let attributes: Attributes?
        public let relationships: Relationships?
    }

    public struct Attributes: Decodable, Sendable {
        public let name: String?
        public let artwork: Artwork?
        public let editorialArtwork: [String: Artwork]?
        public let ttml: String?
        public let ttmlLocalizations: String?
        public let editorialVideo: [String: Video]?
        public let hasLyrics: Bool?

        private enum CodingKeys: String, CodingKey { case name, artwork, editorialArtwork, ttml, ttmlLocalizations, editorialVideo, hasLyrics }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name)
            artwork = try values.decodeIfPresent(Artwork.self, forKey: .artwork)
            editorialArtwork = try values.decodeIfPresent([String: Artwork].self, forKey: .editorialArtwork)
            ttml = try values.decodeIfPresent(String.self, forKey: .ttml)
            editorialVideo = try values.decodeIfPresent([String: Video].self, forKey: .editorialVideo)
            hasLyrics = try values.decodeIfPresent(Bool.self, forKey: .hasLyrics)
            if try !values.contains(.ttmlLocalizations) || values.decodeNil(forKey: .ttmlLocalizations) {
                ttmlLocalizations = nil
            } else if let text = try? values.decode(String.self, forKey: .ttmlLocalizations) {
                ttmlLocalizations = text
            } else {
                // Web応答にはロケールをキーにした辞書もある。順序は日本語優先で固定する。
                let texts = try values.decode([String: String].self, forKey: .ttmlLocalizations)
                let keys = texts.keys.sorted {
                    let left = $0.lowercased().hasPrefix("ja")
                    let right = $1.lowercased().hasPrefix("ja")
                    return left == right ? $0 < $1 : left
                }
                ttmlLocalizations = keys.compactMap { texts[$0] }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
        }
    }

    public struct Artwork: Decodable, Sendable {
        public let url: String?
        public let width: Double?
        public let height: Double?
    }

    public struct ArtistLogo: Equatable, Sendable {
        public let url: URL
        public let aspectRatio: Double
    }

    /// アーティスト本人の透過ロゴのみ。写真・アルバム画像や別IDの素材は代用しない。
    public func artistLogo(resourceID: String) -> ArtistLogo? {
        guard let artist = data.first(where: { $0.id == resourceID && $0.type == "artists" }),
              let logo = artist.attributes?.editorialArtwork?["musicContentColorLogoTrimmed"],
              let template = logo.url else { return nil }
        let ratio: Double
        if let width = logo.width, let height = logo.height, width.isFinite, height.isFinite,
           width > 0, height > 0, (0.2...20).contains(width / height) {
            ratio = width / height
        } else { ratio = 2.5 } // Appleの3000×1200テンプレート
        let raw = template.replacingOccurrences(of: "{w}", with: "1200")
            .replacingOccurrences(of: "{h}", with: String(Int((1200 / ratio).rounded())))
            .replacingOccurrences(of: "{f}", with: "png")
        guard var components = URLComponents(string: raw), components.scheme == "https",
              components.host != nil, components.user == nil, components.password == nil else { return nil }
        // カタログはjpgテンプレートを返すが、ロゴはPNGで受け取り透明部分を保つ。
        if components.path.contains("/image/thumb/"),
           ["jpg", "jpeg", "webp"].contains((components.path as NSString).pathExtension.lowercased()) {
            components.path = (components.path as NSString).deletingPathExtension + ".png"
        }
        guard let url = components.url else { return nil }
        return ArtistLogo(url: url, aspectRatio: ratio)
    }

    public struct Video: Decodable, Sendable {
        public let video: String?
    }

    public struct Relationships: Decodable, Sendable {
        public let albums: AlbumRelationship?
    }

    public struct AlbumRelationship: Decodable, Sendable {
        public let data: [Resource]
    }

    public let data: [Resource]
    public let errors: [APIError]?

    public struct APIError: Decodable, Sendable {
        public let status: String?
        public let code: String?
    }

    private enum CodingKeys: String, CodingKey { case data, errors }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        errors = try values.decodeIfPresent([APIError].self, forKey: .errors)
        if values.contains(.data) {
            data = try values.decode([Resource].self, forKey: .data)
        } else if errors?.isEmpty == false {
            data = []
        } else {
            throw DecodingError.keyNotFound(CodingKeys.data, .init(codingPath: decoder.codingPath, debugDescription: "Missing resource data"))
        }
    }

    public var ttml: String? {
        let attributes = data.first?.attributes
        return [attributes?.ttmlLocalizations, attributes?.ttml]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 別版を曲名で推測せず、曲から返されたアルバムだけを使う。
    public func albumIDs(songID: String) -> [String] {
        guard let song = data.first(where: { $0.id == songID }) else { return [] }
        return (song.relationships?.albums?.data ?? []).compactMap(\.id).filter(Self.isCatalogID)
    }

    public func motionURL(resourceID: String) -> URL? {
        if case .available(let url) = motionInspection(resourceID: resourceID) { return url }
        return nil
    }

    public enum MotionInspection: Equatable, Sendable {
        case available(URL)
        case missingResource
        case omittedVideoField
        case emptyVideoField
        case unsupportedVideoFields([String])
    }

    /// 項目の省略は「この認証経路では確認不能」。明示的な空辞書とは区別する。
    public func motionInspection(resourceID: String) -> MotionInspection {
        motionInspection(resourceID: resourceID, keys: ["motionDetailSquare", "motionSquareVideo1x1", "motionDetailTall"])
    }

    /// アーティストの見出し用。アルバム用の動画や別IDの素材を代用しない。
    public func artistMotionInspection(resourceID: String) -> MotionInspection {
        motionInspection(resourceID: resourceID, keys: ["motionArtistSquare1x1", "motionArtistFullscreen16x9", "motionArtistWide16x9"])
    }

    private func motionInspection(resourceID: String, keys: [String]) -> MotionInspection {
        guard let item = data.first(where: { $0.id == resourceID }) else { return .missingResource }
        guard let videos = item.attributes?.editorialVideo else { return .omittedVideoField }
        guard !videos.isEmpty else { return .emptyVideoField }
        for key in keys {
            guard let value = videos[key]?.video, let url = URL(string: value),
                  url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { continue }
            return .available(url)
        }
        return .unsupportedVideoFields(videos.keys.sorted())
    }

    public static func isCatalogID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// 構成要素を検証し、クエリはURLComponentsでエンコードする。
    public static func url(storefront: String, kind: String, id: String, lyrics: String? = nil) -> URL? {
        guard storefront.utf8.count == 2, storefront.utf8.allSatisfy({ (97...122).contains($0) }),
              ["songs", "albums", "artists"].contains(kind), isCatalogID(id),
              lyrics == nil || (kind == "songs" && ["syllable-lyrics", "lyrics"].contains(lyrics!)) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "amp-api.music.apple.com"
        components.path = "/v1/catalog/\(storefront)/\(kind)/\(id)" + (lyrics.map { "/\($0)" } ?? "")
        if lyrics != nil {
            components.queryItems = [URLQueryItem(name: "l[lyrics]", value: "ja"), URLQueryItem(name: "extend", value: "ttmlLocalizations")]
        } else {
            components.queryItems = [URLQueryItem(name: "extend", value: kind == "artists" ? "editorialVideo,editorialArtwork" : "editorialVideo")]
            if kind == "songs" { components.queryItems?.append(URLQueryItem(name: "include", value: "albums")) }
        }
        return components.url
    }
}
