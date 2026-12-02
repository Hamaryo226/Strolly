import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class PlayHistoryLoader {
    struct Revision: Equatable {
        let version: Int
        let deletions: Int
    }

    struct ReadRequest: Sendable {
        let cursor: PlayHistoryPage.Cursor?
        let limit: Int
        var previous: PlayHistoryPage? = nil
        var changes: Set<UUID>? = nil

        func fetch(in container: ModelContainer) throws -> PlayHistoryPage {
            let context = ModelContext(container)
            if let previous, let changes, let page = try? previous.updating(changes, in: context) { return page }
            return try PlayHistoryPage.load(after: cursor, limit: limit, in: context)
        }
    }

    typealias Read = @MainActor (ReadRequest, ModelContainer) async -> PlayHistoryPage?

    private struct Snapshot {
        let revision: Revision
        var page: PlayHistoryPage
    }

    private static let pageSize = 200
    private let records: RecordChanges
    private let read: Read
    private let reader = RecordPageReader()
    private var loaded: Snapshot?

    private(set) var refreshFailed = false
    private(set) var nextPageFailed = false

    init(records: RecordChanges? = nil, read: Read? = nil) {
        self.records = records ?? .shared
        self.read = read ?? { request, container in
            await RecordPageReader.fetch { try request.fetch(in: container) }
        }
    }

    var revision: Revision {
        Revision(version: records.playHistoryVersion, deletions: records.deletions)
    }

    var page: PlayHistoryPage? {
        guard let loaded, loaded.revision.deletions == records.deletions else { return nil }
        return loaded.page
    }

    func refresh(_ revision: Revision, in container: ModelContainer) async {
        await reader.run {
            guard revision == self.revision, self.loaded?.revision != revision else { return }
            self.refreshFailed = false
            let previous = self.loaded
            let changes = previous.flatMap { snapshot -> Set<UUID>? in
                guard snapshot.revision.deletions == revision.deletions else { return nil }
                return self.records.playHistoryIDsChanged(after: snapshot.revision.version)
            }
            let limit = max(Self.pageSize, previous?.page.entries.count ?? 0)
            let request = ReadRequest(cursor: nil, limit: limit, previous: previous?.page, changes: changes)
            let page = await self.read(request, container)
            guard !Task.isCancelled, revision == self.revision else { return }
            if let page {
                if previous?.page.next != page.next || previous?.revision.deletions != revision.deletions {
                    self.nextPageFailed = false
                }
                self.loaded = Snapshot(revision: revision, page: page)
            } else {
                self.refreshFailed = true
            }
        }
    }

    func loadNext(after cursor: PlayHistoryPage.Cursor, in container: ModelContainer) async {
        await reader.run {
            let deletions = self.records.deletions
            guard !self.nextPageFailed, self.loaded?.revision.deletions == deletions,
                  self.loaded?.page.next == cursor else { return }
            let page = await self.read(ReadRequest(cursor: cursor, limit: Self.pageSize), container)
            guard !Task.isCancelled, deletions == self.records.deletions else { return }
            if let page {
                self.loaded?.page.append(page)
            } else {
                self.nextPageFailed = true
            }
        }
    }

    func retryNextPage() {
        nextPageFailed = false
    }
}
