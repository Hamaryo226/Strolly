import Foundation

/// システムが返す再生中の項目と、自分で渡したキューを照合する。
/// 外部で選ばれた別の並びを、古い並びの続きだと誤認しない。
public enum PlaybackQueueCursor {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let itemID: String?
        public init(id: String, itemID: String?) { self.id = id; self.itemID = itemID }
    }

    /// 同じ曲が複数回あっても、曲IDではなくキュー項目IDから後続範囲を決める。
    public static func followingIndices(currentID: String?, in entries: [Entry]) -> Range<Int> {
        guard let currentID, let index = entries.firstIndex(where: { $0.id == currentID }) else { return 0..<0 }
        return (index + 1)..<entries.count
    }

    public static func index(of id: String, itemID: String?, in entries: [Entry], expected: Int?, previous: Int?, starting: Bool) -> Int? {
        index(of: id, itemID: itemID, in: entries, expected: expected, previous: previous, starting: starting,
              entryID: { $0.id }, mediaID: { $0.itemID })
    }

    /// 項目IDはキュー内で一意。現在の位置が同じなら他の項目やメディア情報を読まない。
    public static func index<Item>(of id: String, itemID: @autoclosure () -> String?, in entries: [Item],
                                   expected: Int?, previous: Int?, starting: Bool,
                                   entryID: (Item) -> String, mediaID: (Item) -> String?) -> Int? {
        if let previous, entries.indices.contains(previous), entryID(entries[previous]) == id { return previous }
        if let exact = entries.firstIndex(where: { entryID($0) == id }) { return exact }
        guard let itemID = itemID() else { return nil }
        if let expected, entries.indices.contains(expected), mediaID(entries[expected]) == itemID { return expected }
        if starting { return entries.firstIndex { mediaID($0) == itemID } }
        if let previous, previous < Int.max, entries.indices.contains(previous + 1), mediaID(entries[previous + 1]) == itemID { return previous + 1 }
        return nil
    }
}
