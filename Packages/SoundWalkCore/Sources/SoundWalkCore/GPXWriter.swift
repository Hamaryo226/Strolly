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
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime]
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<gpx version="1.1" creator="\#(escape(creator))" xmlns="http://www.topografix.com/GPX/1/1">"#,
            "  <metadata><name>\(escape(name))</name></metadata>",
        ]
        for track in tracks where !track.route.segments.isEmpty {
            lines.append("  <trk>")
            lines.append("    <name>\(escape(track.name))</name>")
            for segment in track.route.segments where !segment.points.isEmpty {
                lines.append("    <trkseg>")
                for point in segment.points {
                    let lat = String(format: "%.7f", point.coordinate.latitude)
                    let lon = String(format: "%.7f", point.coordinate.longitude)
                    lines.append(#"      <trkpt lat="\#(lat)" lon="\#(lon)"><time>\#(time.string(from: point.timestamp))</time></trkpt>"#)
                }
                lines.append("    </trkseg>")
            }
            lines.append("  </trk>")
        }
        lines.append("</gpx>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
