import Compression
import Foundation

enum RecordBackupArchive {
    static let magic = Data("FNBK".utf8)
    private static let chunkSize = 64 * 1_024
    private static let memoryLimit = 4 * 1_024 * 1_024

    static func withJSON<Result>(from url: URL, _ read: (Data) throws -> Result) throws -> Result {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try input.read(upToCount: magic.count) == magic else {
            // 古いバックアップの圧縮されていないJSONも読める。
            return try read(Data(contentsOf: url, options: .mappedIfSafe))
        }

        let filter = try InputFilter(.decompress, using: .lzfse, bufferCapacity: chunkSize) { count in
            try Task.checkCancellation()
            return try input.read(upToCount: count)
        }
        var buffered = Data()
        var temporary: URL?
        var output: FileHandle?
        defer {
            try? output?.close()
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
        }

        while let chunk = try filter.readData(ofLength: chunkSize) {
            try Task.checkCancellation()
            if output == nil, buffered.count + chunk.count > memoryLimit {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(".strolly-restore-\(UUID())")
                temporary = url
                try buffered.write(to: url)
                buffered = Data()
                output = try FileHandle(forWritingTo: url)
                try output?.seekToEnd()
            }
            if let output { try output.write(contentsOf: chunk) }
            else { buffered.append(chunk) }
        }

        if let temporary {
            try output?.close()
            output = nil
            return try read(Data(contentsOf: temporary, options: .alwaysMapped))
        }
        return try read(buffered)
    }
}
