import Foundation

/// Indexes the representatives of overlapping, equal-sized markers in screen coordinates.
public struct ScreenClusterGrid {
    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    private struct Representative {
        let point: CGPoint
        let index: Int
    }

    private let side: CGFloat
    private var smallGroup: [Representative] = []
    private var cells: [Cell: Representative] = [:]

    public init(side: CGFloat) {
        precondition(side.isFinite && side > 0)
        self.side = side
    }

    /// Returns the first overlapping representative by insertion index, or registers this point.
    /// Callers pass increasing indices. Selected markers can remain separate by bypassing the index.
    public mutating func mergeOrInsert(_ point: CGPoint, index: Int) -> Int? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        if cells.isEmpty {
            if let match = smallGroup.first(where: { overlaps(point, $0.point) }) { return match.index }
            if smallGroup.count < 128 {
                smallGroup.append(Representative(point: point, index: index))
                return nil
            }
            // For a few representatives a direct scan costs less than setting up a grid.
            cells.reserveCapacity(smallGroup.count * 2)
            for representative in smallGroup {
                if let cell = cell(containing: representative.point) { cells[cell] = representative }
            }
            smallGroup.removeAll()
        }
        guard let cell = cell(containing: point) else { return nil }

        var first: Int?
        // A representative can only overlap its own cell or one of its eight neighbors.
        for row in (cell.y - 1)...(cell.y + 1) {
            for column in (cell.x - 1)...(cell.x + 1) {
                guard let neighbor = cells[Cell(x: column, y: row)] else { continue }
                if let first, first <= neighbor.index { continue }
                guard overlaps(point, neighbor.point) else { continue }
                first = neighbor.index
            }
        }
        if let first { return first }
        cells[cell] = Representative(point: point, index: index)
        return nil
    }

    private func cell(containing point: CGPoint) -> Cell? {
        guard let x = Int(exactly: floor(point.x / side)), let y = Int(exactly: floor(point.y / side)),
              x > Int.min, x < Int.max, y > Int.min, y < Int.max else { return nil }
        return Cell(x: x, y: y)
    }

    private func overlaps(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < side && abs(a.y - b.y) < side
    }
}
