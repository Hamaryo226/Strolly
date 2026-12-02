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

    func testFileWriterPreservesTheDocumentAcrossBufferFlushes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("track.gpx")
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        let tracks = [testTrack("1曲目 <&>"), testTrack("2曲目 — アーティスト")]
        try GPXWriter.write(to: file, name: "記録 & 散歩", creator: "A \"B\"") { append in
            for track in tracks { try append(track) }
        }
        try file.close()

        let contents = try Data(contentsOf: url)
        XCTAssertGreaterThan(contents.count, 128 * 1024)
        XCTAssertEqual(contents, Data(GPXWriter.gpx(name: "記録 & 散歩", tracks: tracks, creator: "A \"B\"").utf8))
    }

    func testCancellationDuringFileWritingStopsBeforeCompletingTheDocument() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cancelled.gpx")
        try Data().write(to: url)
        let track = testTrack("Long track")
        let task = Task {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try GPXWriter.write(to: file, name: "Walk") { append in
                try append(track)
                withUnsafeCurrentTask { $0?.cancel() }
                try append(track)
            }
        }
        do {
            try await task.value
            XCTFail("Expected export cancellation")
        } catch is CancellationError {
            let partial = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(partial.contains("<trkpt "))
            XCTAssertFalse(partial.contains("</gpx>"))
        }
    }

    private func testTrack(_ name: String) -> GPXWriter.Track {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<1024).map { index in
            TimedCoordinate(timestamp: base + Double(index),
                            coordinate: GeoPoint(latitude: 35 + Double(index) / 100_000, longitude: 139.5))
        }
        let segment = RouteSegment(songStartMs: 0, songEndMs: 1_023_000, points: points)
        return GPXWriter.Track(name: name, route: PlayRoute(segments: [segment], hasApproximateEdges: false))
    }
}
