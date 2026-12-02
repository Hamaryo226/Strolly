import Compression
import Foundation
import XCTest

final class RecordBackupArchiveTests: XCTestCase {
    func testLegacyJSONAndSmallCompressedBackup() throws {
        let json = Data(#"{"version":1,"title":"朝の散歩"}"#.utf8)
        try withFile(json) { url in
            try RecordBackupArchive.withJSON(from: url) { XCTAssertEqual($0, json) }
        }
        try withFile(compress(json)) { url in
            try RecordBackupArchive.withJSON(from: url) { XCTAssertEqual($0, json) }
        }
    }

    func testLargeCompressedBackupAndTruncatedStream() throws {
        let json = Data(("[\"" + String(repeating: "バックアップ", count: 250_000) + "\"]").utf8)
        let compressed = try compress(json)
        try withFile(compressed) { url in
            try RecordBackupArchive.withJSON(from: url) { XCTAssertEqual($0, json) }
        }
        try withFile(compressed.dropLast()) { url in
            XCTAssertThrowsError(try RecordBackupArchive.withJSON(from: url) { $0.count })
        }
    }

    private func compress(_ json: Data) throws -> Data {
        var compressed = RecordBackupArchive.magic
        let writer = try OutputFilter(.compress, using: .lzfse) { chunk in
            if let chunk { compressed.append(chunk) }
        }
        try writer.write(json)
        try writer.finalize()
        return compressed
    }

    private func withFile(_ bytes: Data, _ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)
        try body(url)
    }
}
