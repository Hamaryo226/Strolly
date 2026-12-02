import Foundation
import SoundWalkCore

/// SQLite の保存を待つ位置だけを、書き込みキュー上で追記する。
final class PendingLocationJournal {
    struct Entry {
        let sessionID: UUID
        let revision: Int
        let fix: RecordingInputWriter.Fix
    }

    private let url: URL
    private var writer: FileHandle?
    private var length: UInt64 = 0
    // セッション UUID (16 バイト)、入力番号 (8)、時刻・緯度・経度・精度・速度 (各 8)。
    private static let entrySize = 64
    private static let entriesPerWrite = 128
    private var encodedEntries = Data(count: entrySize)

    init(url: URL) { self.url = url }

    func append(_ entry: Entry) throws {
        let handle = try openForAppend()
        if encodedEntries.count != Self.entrySize { encodedEntries.count = Self.entrySize }
        encodedEntries.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            Self.encode(entry, to: bytes.baseAddress!)
        }
        try writeEncoded(to: handle)
    }

    func append(count: Int, entryAt: (Int) -> Entry) throws {
        guard count > 0 else { return }
        let handle = try openForAppend()
        for start in stride(from: 0, to: count, by: Self.entriesPerWrite) {
            let batchCount = min(Self.entriesPerWrite, count - start)
            let byteCount = batchCount * Self.entrySize
            if encodedEntries.count != byteCount { encodedEntries.count = byteCount }
            encodedEntries.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for offset in 0..<batchCount {
                    let destination = bytes.baseAddress!.advanced(by: offset * Self.entrySize)
                    Self.encode(entryAt(start + offset), to: destination)
                }
            }
            try writeEncoded(to: handle)
        }
    }

    private func writeEncoded(to handle: FileHandle) throws {
        do {
            try handle.write(contentsOf: encodedEntries)
            length += UInt64(encodedEntries.count)
        } catch {
            // 短い書き込みで末尾が欠けても、次の追記を完全なレコードの境界に戻す。
            try? handle.close()
            writer = nil
            throw error
        }
    }

    private static func encode(_ entry: Entry, to destination: UnsafeMutableRawPointer) {
        withUnsafeBytes(of: entry.sessionID.uuid) { uuid in
            destination.copyMemory(from: uuid.baseAddress!, byteCount: uuid.count)
        }
        func store(_ value: UInt64, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { source in
                destination.advanced(by: offset).copyMemory(from: source.baseAddress!, byteCount: source.count)
            }
        }
        let point = entry.fix.point
        store(UInt64(entry.revision), at: 16)
        store(point.timestamp.timeIntervalSinceReferenceDate.bitPattern, at: 24)
        store(point.coordinate.latitude.bitPattern, at: 32)
        store(point.coordinate.longitude.bitPattern, at: 40)
        store(entry.fix.accuracy.bitPattern, at: 48)
        store(entry.fix.speed.bitPattern, at: 56)
    }

    func entries() throws -> [Entry] {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        return data.withUnsafeBytes { bytes in
            let count = bytes.count / Self.entrySize
            return (0..<count).compactMap { index in
                let offset = index * Self.entrySize
                func value(at byte: Int) -> UInt64 {
                    UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + byte, as: UInt64.self))
                }
                guard let revision = Int(exactly: value(at: 16)), revision > 0 else { return nil }
                let time = Double(bitPattern: value(at: 24))
                guard time.isFinite else { return nil }
                let uuid = bytes.loadUnaligned(fromByteOffset: offset, as: uuid_t.self)
                let point = TimedCoordinate(
                    timestamp: Date(timeIntervalSinceReferenceDate: time),
                    coordinate: GeoPoint(latitude: Double(bitPattern: value(at: 32)),
                                         longitude: Double(bitPattern: value(at: 40))))
                return Entry(sessionID: UUID(uuid: uuid), revision: revision,
                             fix: .init(point: point, accuracy: Double(bitPattern: value(at: 48)),
                                        speed: Double(bitPattern: value(at: 56))))
            }
        }
    }

    func clear() throws {
        if let writer {
            guard length > 0 else { return }
            do {
                try writer.truncate(atOffset: 0)
                try writer.seek(toOffset: 0)
                length = 0
            } catch {
                // ファイル位置が不明なハンドルで次の位置を書かない。
                try? writer.close()
                self.writer = nil
                throw error
            }
        } else {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
        }
    }

    private func openForAppend() throws -> FileHandle {
        if let writer { return writer }
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
            var file = url
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try file.setResourceValues(resources)
        }
        let handle = try FileHandle(forWritingTo: url)
        let existingLength = try handle.seekToEnd()
        length = existingLength - existingLength % UInt64(Self.entrySize)
        if length != existingLength {
            try handle.truncate(atOffset: length)
            try handle.seek(toOffset: length)
        }
        writer = handle
        return handle
    }
}
