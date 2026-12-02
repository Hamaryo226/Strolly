import Foundation
import SwiftData

/// 読み取る順序をIDで確定し、その時点で存在するモデルだけを小分けに取得する。
enum StoredRecordBatches {
    static func forEach<Model: PersistentModel>(
        _ descriptor: FetchDescriptor<Model>, in context: ModelContext, batchSize: Int,
        _ visit: (Model) throws -> Void
    ) throws {
        try scan(descriptor, in: context, batchSize: batchSize) {
            try visit($0)
            return true
        }
    }

    static func scan<Model: PersistentModel>(
        _ descriptor: FetchDescriptor<Model>, in context: ModelContext, batchSize: Int,
        _ shouldContinue: (Model) throws -> Bool
    ) throws {
        try Task.checkCancellation()
        var selection = descriptor
        selection.includePendingChanges = false
        let ids = try context.fetchIdentifiers(selection)
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            let continues = try autoreleasepool {
                // 遅延取得のモデルは、確定したIDが途中で消えると値にアクセスできない。
                var query = FetchDescriptor<Model>(predicate: #Predicate { batch.contains($0.persistentModelID) })
                query.includePendingChanges = false
                query.propertiesToFetch = selection.propertiesToFetch
                query.relationshipKeyPathsForPrefetching = selection.relationshipKeyPathsForPrefetching
                let rows = try context.fetch(query)
                let byID = Dictionary(uniqueKeysWithValues: rows.lazy.map { ($0.persistentModelID, $0) })
                for id in batch {
                    try Task.checkCancellation()
                    if let row = byID[id], try !shouldContinue(row) { return false }
                }
                return true
            }
            if !continues { return }
        }
    }
}
