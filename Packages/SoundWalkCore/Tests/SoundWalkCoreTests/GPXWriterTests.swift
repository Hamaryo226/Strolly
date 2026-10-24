import XCTest
@testable import SoundWalkCore

final class GPXWriterTests: XCTestCase {
    func testWritesOneTrackPerSongAndOneSegmentPerRun() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ t: Double, _ lat: Double) -> TimedCoordinate {
            TimedCoordinate(timestamp: base + t, coordinate: GeoPoint(latitude: lat, longitude: 139.5))
        }
        let route = PlayRoute(segments: [
            RouteSegment(songStartMs: 0, songEndMs: 60_000, points: [point(0, 35.0), point(60, 35.001)]),
            RouteSegment(songStartMs: 60_000, songEndMs: 120_000, points: [point(90, 35.002), point(150, 35.003)]),
        ], hasApproximateEdges: false)
        let gpx = GPXWriter.gpx(name: "10月23日", tracks: [GPXWriter.Track(name: "Song <1> & \"A\"", route: route)])
        XCTAssertTrue(gpx.hasPrefix(#"<?xml version="1.0""#))
        XCTAssertEqual(gpx.components(separatedBy: "<trk>").count - 1, 1)
        XCTAssertEqual(gpx.components(separatedBy: "<trkseg>").count - 1, 2)
        XCTAssertEqual(gpx.components(separatedBy: "<trkpt ").count - 1, 4)
        XCTAssertTrue(gpx.contains("Song &lt;1&gt; &amp; &quot;A&quot;"))
        XCTAssertTrue(gpx.contains(#"lat="35.0010000" lon="139.5000000""#))
        XCTAssertTrue(gpx.contains("<time>2027-01-15T08:00:00Z</time>"))
        // XML として読める
        XCTAssertNoThrow(try XMLDocument(xmlString: gpx))
    }
}
