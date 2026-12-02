import Foundation

/// 記録したルートを GPX 1.1 にする（ほかの地図・運動のアプリに渡す）。
/// 曲ごとに1本のトラック（名前は「曲名 — アーティスト」）、一時停止で分かれた所はトラックの区間に分ける
public enum GPXWriter {
    public struct Track: Sendable {
        public let name: String
        public let route: PlayRoute

        public init(name: String, route: PlayRoute) {
            self.name = name
            self.route = route
        }
    }

    public static func gpx(name: String, tracks: [Track], creator: String = "Footnote") -> String {
        let writer = Encoder()
        var document = header(name: name, creator: creator)
        for track in tracks {
            writer.write(track, checkCancellation: {}) { document += $0 }
        }
        document += footer
        return document
    }

    /// 読み込んだ曲を順に書き込む。呼び出し側がファイルを閉じ、失敗時は途中の内容を片付ける。
    public static func write(to file: FileHandle, name: String, creator: String = "Footnote",
                             tracks: (_ append: (Track) throws -> Void) throws -> Void) throws {
        try Task.checkCancellation()
        let writer = Encoder()
        let chunkSize = 64 * 1024
        var bytes = Data(capacity: chunkSize)
        func append(_ fragment: String) throws {
            bytes.append(contentsOf: fragment.utf8)
            if bytes.count >= chunkSize {
                try file.write(contentsOf: bytes)
                bytes.removeAll(keepingCapacity: true)
            }
        }
        try append(header(name: name, creator: creator))
        try tracks { track in
            try writer.write(track, checkCancellation: { try Task.checkCancellation() }, append: append)
        }
        try Task.checkCancellation()
        try append(footer)
        if !bytes.isEmpty { try file.write(contentsOf: bytes) }
    }

    private static let footer = "</gpx>\n"

    private static func header(name: String, creator: String) -> String {
        #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n" +
        #"<gpx version="1.1" creator="\#(escape(creator))" xmlns="http://www.topografix.com/GPX/1/1">"# + "\n" +
        "  <metadata><name>\(escape(name))</name></metadata>\n"
    }

    private struct Encoder {
        private let time: ISO8601DateFormatter

        init() {
            time = ISO8601DateFormatter()
            time.formatOptions = [.withInternetDateTime]
        }

        func write(_ track: Track, checkCancellation: () throws -> Void, append: (String) throws -> Void) rethrows {
            try checkCancellation()
            guard !track.route.segments.isEmpty else { return }
            try append("  <trk>\n    <name>\(escape(track.name))</name>\n")
            for segment in track.route.segments where !segment.points.isEmpty {
                try append("    <trkseg>\n")
                for (index, point) in segment.points.enumerated() {
                    if index.isMultiple(of: 256) { try checkCancellation() }
                    let lat = String(format: "%.7f", point.coordinate.latitude)
                    let lon = String(format: "%.7f", point.coordinate.longitude)
                    try append(#"      <trkpt lat="\#(lat)" lon="\#(lon)"><time>\#(time.string(from: point.timestamp))</time></trkpt>"# + "\n")
                }
                try append("    </trkseg>\n")
            }
            try append("  </trk>\n")
        }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
