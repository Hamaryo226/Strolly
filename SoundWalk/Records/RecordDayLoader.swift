import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class RecordDayLoader {
    struct Revision: Equatable {
        let version: Int
        let deletions: Int
        let timeZone: TimeZone

        var calendar: Calendar {
            var calendar = Calendar.current
            calendar.timeZone = timeZone
            return calendar
        }
    }

    struct ReadRequest: Sendable {
        let calendar: Calendar
        var startingAt: Date? = nil
        var previous: RecordDay.Page? = nil
        var changes: Set<UUID>? = nil

        func fetch(in container: ModelContainer) throws -> RecordDay.Page {
            let context = ModelContext(container)
            if let previous, let changes,
               let page = try? RecordDay.updatePage(previous, changing: changes, calendar: calendar, in: context) {
                return page
            }
            return try RecordDay.loadPage(calendar: calendar, startingAt: startingAt, keeping: previous?.coveredFrom, in: context)
        }
    }

    typealias Read = @MainActor (ReadRequest, ModelContainer) async -> RecordDay.Page?

    private struct Snapshot {
        let revision: Revision
        var page: RecordDay.Page
    }

    private let records: RecordChanges
    private let read: Read
    private let reader = RecordPageReader()
    private var loaded: Snapshot?
    private(set) var refreshFailed = false
    private(set) var earlierFailed = false

    init(records: RecordChanges? = nil, read: Read? = nil) {
        self.records = records ?? .shared
        self.read = read ?? { request, container in
            await RecordPageReader.fetch { try request.fetch(in: container) }
        }
    }

    func revision(in timeZone: TimeZone) -> Revision {
        Revision(version: records.summaryVersion, deletions: records.deletions, timeZone: timeZone)
    }

    func page(in timeZone: TimeZone) -> RecordDay.Page? {
        guard let loaded, loaded.revision.deletions == records.deletions,
              loaded.revision.timeZone == timeZone else { return nil }
        return loaded.page
    }

    func refresh(_ revision: Revision, in container: ModelContainer) async {
        await reader.run {
            guard revision == self.revision(in: revision.timeZone), self.loaded?.revision != revision else { return }
            self.refreshFailed = false
            let previous = self.loaded?.revision.timeZone == revision.timeZone ? self.loaded : nil
            let changes = previous.flatMap { snapshot -> Set<UUID>? in
                guard snapshot.revision.deletions == revision.deletions else { return nil }
                return self.records.summaryPlayIDsChanged(after: snapshot.revision.version)
            }
            let request = ReadRequest(calendar: revision.calendar, previous: previous?.page, changes: changes)
            let page = await self.read(request, container)
            guard !Task.isCancelled, revision == self.revision(in: revision.timeZone) else { return }
            if let page {
                if previous?.page.olderDay != page.olderDay || previous?.revision.deletions != revision.deletions {
                    self.earlierFailed = false
                }
                self.loaded = Snapshot(revision: revision, page: page)
            } else {
                self.refreshFailed = true
            }
        }
    }

    func loadEarlier(_ day: Date, in timeZone: TimeZone, container: ModelContainer) async {
        await reader.run {
            let revision = self.revision(in: timeZone)
            guard !self.earlierFailed, self.loaded?.revision.deletions == revision.deletions,
                  self.loaded?.revision.timeZone == timeZone, self.loaded?.page.olderDay == day else { return }
            let page = await self.read(ReadRequest(calendar: revision.calendar, startingAt: day), container)
            guard !Task.isCancelled, revision.deletions == self.records.deletions else { return }
            if let page {
                self.loaded?.page.append(page)
            } else {
                self.earlierFailed = true
            }
        }
    }

    func retryEarlier() {
        earlierFailed = false
    }
}
