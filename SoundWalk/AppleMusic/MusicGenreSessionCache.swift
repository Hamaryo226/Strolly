import Foundation

/// 画面を閉じたりメモリから外れたりしたジャンルを、同じ起動中に読み直せるよう一時保存する。
actor MusicGenreSessionCache {
    struct Snapshot: Codable, Sendable {
        let sections: [MusicHomeSection]
        let loadedAt: Date

        func remainingFreshness(at now: Date, freshFor: TimeInterval) -> Duration? {
            let age = now.timeIntervalSince(loadedAt)
            guard age >= 0, age < freshFor else { return nil }
            return .seconds(freshFor - age)
        }
    }

    private let directory: URL
    private let pageLimit: Int
    private let maximumPageBytes = 256 * 1024
    private var recentlyUsed: [String] = []
    private var prepared = false

    init(directory: URL, pageLimit: Int = 50) {
        precondition(pageLimit > 0)
        self.directory = directory
        self.pageLimit = pageLimit
    }

    func snapshot(for id: String) -> Snapshot? {
        guard !Task.isCancelled, let url = file(for: id), recentlyUsed.contains(id) else { return nil }
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size > 0, size <= maximumPageBytes,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        touch(id)
        return snapshot
    }

    func store(_ snapshot: Snapshot, for id: String) {
        guard !Task.isCancelled, let url = file(for: id),
              let data = try? JSONEncoder().encode(snapshot), data.count <= maximumPageBytes else { return }
        let fileManager = FileManager.default
        do {
            if !prepared {
                // 前のプロセスが残した一時ファイルは引き継がない。
                if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
                prepared = true
            }
            if !fileManager.fileExists(atPath: directory.path) {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .atomic)
            touch(id)
            while recentlyUsed.count > pageLimit {
                let oldest = recentlyUsed.removeFirst()
                if let oldFile = file(for: oldest) { try? fileManager.removeItem(at: oldFile) }
            }
        } catch { /* 一時保存に失敗しても、取得済みの一覧は画面に返す。 */ }
    }

    private func touch(_ id: String) {
        recentlyUsed.removeAll { $0 == id }
        recentlyUsed.append(id)
    }

    private func file(for id: String) -> URL? {
        let filenameCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !id.isEmpty, id.utf8.count <= 64,
              id.unicodeScalars.allSatisfy({ filenameCharacters.contains($0) }) else { return nil }
        return directory.appendingPathComponent(id, isDirectory: false).appendingPathExtension("json")
    }
}
