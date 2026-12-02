import Foundation
import XCTest
@testable import SoundWalkCore

final class ScreenClusterGridTests: XCTestCase {
    func testKeepsFirstRepresentativeAcrossCellBoundaries() {
        var grid = ScreenClusterGrid(side: 10)
        XCTAssertNil(grid.mergeOrInsert(CGPoint(x: 1, y: 0), index: 0))
        XCTAssertNil(grid.mergeOrInsert(CGPoint(x: -9, y: 0), index: 1))
        for index in 2...128 {
            XCTAssertNil(grid.mergeOrInsert(CGPoint(x: 20 * index, y: 0), index: index))
        }
        XCTAssertEqual(grid.mergeOrInsert(CGPoint(x: -4, y: 0), index: 129), 0)
        XCTAssertEqual(grid.mergeOrInsert(CGPoint(x: -10, y: -9), index: 129), 1)
        XCTAssertNil(grid.mergeOrInsert(CGPoint(x: 1, y: 10), index: 129))
    }

    func testMatchesOrderedLinearScanForMixedAnchorPositions() {
        for side: CGFloat in [12, 53] {
            var grid = ScreenClusterGrid(side: side)
            var representatives: [CGPoint] = []
            var sample: UInt64 = 4321
            for index in 0..<2_000 {
                sample = sample &* 2_862_933_555_777_941_757 &+ 3_037_000_493
                let x = Int(sample >> 32) % 2_000 - 1_000
                sample = sample &* 2_862_933_555_777_941_757 &+ 3_037_000_493
                let y = Int(sample >> 32) % 2_000 - 1_000
                let point = index.isMultiple(of: 3) ? CGPoint(x: x % 25, y: y % 25) : CGPoint(x: x, y: y)
                let expected = representatives.firstIndex { abs($0.x - point.x) < side && abs($0.y - point.y) < side }
                XCTAssertEqual(grid.mergeOrInsert(point, index: representatives.count), expected)
                if expected == nil { representatives.append(point) }
            }
        }
    }
}
