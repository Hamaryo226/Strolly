import UIKit
import XCTest

final class WidgetArtworkStoreTests: XCTestCase {
    func testRemoteArtworkIsReusedAcrossStoreInstances() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = URL(string: "https://images.example.com/cover.jpg?v=1")!
        let revised = URL(string: "https://images.example.com/cover.jpg?v=2")!
        let red = artwork(.red)
        let blue = artwork(.blue)
        let store = WidgetArtworkStore(folder: folder)
        let path = try XCTUnwrap(store.write(red, for: source))
        let file = folder.appendingPathComponent(path)
        let bytes = try Data(contentsOf: file)
        let reopened = WidgetArtworkStore(folder: folder)
        XCTAssertEqual(reopened.cachedFile(for: source), path)
        XCTAssertEqual(reopened.write(blue, for: source), path)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNil(reopened.cachedFile(for: revised))
        XCTAssertNotEqual(reopened.write(blue, for: revised), path)

        try Data().write(to: file)
        XCTAssertNil(reopened.cachedFile(for: source))
        XCTAssertEqual(reopened.write(red, for: source), path)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testPruneKeepsThePublishedArtworkAndTheMostRecentlyReusedImage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = artwork(.red)
        let store = WidgetArtworkStore(folder: folder)
        let files = try (0..<27).map { index -> (URL, String) in
            let source = URL(string: "https://images.example.com/cover-\(index).jpg")!
            let path = try XCTUnwrap(store.write(image, for: source))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index))],
                                                  ofItemAtPath: folder.appendingPathComponent(path).path)
            return (source, path)
        }
        let published = files[0].1
        let reused = files[1]
        XCTAssertEqual(store.cachedFile(for: reused.0), reused.1)
        store.prune(keeping: published)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(published).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(reused.1).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(files[2].1).path))
        let directory = folder.appendingPathComponent(published).deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 24)
    }

    func testLocalArtworkCanBeReplacedAtTheSameSourcePath() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WidgetArtworkStore(folder: folder)
        let source = folder.appendingPathComponent("original.jpg")
        let first = try XCTUnwrap(store.write(artwork(.red), for: source))
        XCTAssertNil(store.cachedFile(for: source))
        let second = try XCTUnwrap(store.write(artwork(.blue), for: source))
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(try Data(contentsOf: folder.appendingPathComponent(first)),
                          try Data(contentsOf: folder.appendingPathComponent(second)))
    }

    private func artwork(_ color: UIColor) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
        return UIGraphicsImageRenderer(size: rect.size).image { _ in
            color.setFill()
            UIRectFill(rect)
        }
    }
}
