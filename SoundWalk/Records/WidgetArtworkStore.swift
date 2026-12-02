import CryptoKit
import UIKit

/// ウィジェットとライブアクティビティ向けの縮小画像。呼び出し側のキューで直列に扱う。
struct WidgetArtworkStore {
    private static let subdirectory = "WidgetArtwork"
    private static let hexDigits = Array("0123456789abcdef".utf8)
    private let directory: URL

    init(folder: URL) {
        directory = folder.appendingPathComponent(Self.subdirectory, isDirectory: true)
    }

    func cachedFile(for source: URL) -> String? {
        guard let name = Self.fileName(for: source) else { return nil }
        let file = directory.appendingPathComponent(name)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else { return nil }
        // 再生順に保持するので、聴き直した画像を古い順の整理で消さない。
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return Self.relativePath(name)
    }

    func write(_ image: UIImage, for source: URL) -> String? {
        if let existing = cachedFile(for: source) { return existing }
        guard let bytes = image.jpegData(compressionQuality: 0.85) else { return nil }
        let name = Self.fileName(for: source) ?? "local-\(UUID().uuidString).jpg"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: directory.appendingPathComponent(name), options: .atomic)
            return Self.relativePath(name)
        } catch {
            return nil
        }
    }

    func prune(keeping current: String?) {
        let dateKey: URLResourceKey = .contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: [dateKey]) else { return }
        let images = files.filter { $0.pathExtension == "jpg" }
        guard images.count > 24 else { return }
        let keepCurrent = images.contains { Self.relativePath($0.lastPathComponent) == current }
        let others = images.compactMap { file -> (URL, Date)? in
            guard Self.relativePath(file.lastPathComponent) != current else { return nil }
            let date = try? file.resourceValues(forKeys: [dateKey]).contentModificationDate
            return (file, date ?? .distantPast)
        }
        for (file, _) in others.sorted(by: { $0.1 > $1.1 }).dropFirst(keepCurrent ? 23 : 24) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func relativePath(_ name: String) -> String { "\(subdirectory)/\(name)" }

    private static func fileName(for url: URL) -> String? {
        // 端末内の画像は同じパスに差し替えられることがある。
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = String(decoding: digest.flatMap { [hexDigits[Int($0 >> 4)], hexDigits[Int($0 & 0xf)]] }, as: UTF8.self)
        return "v1-\(name).jpg"
    }
}
