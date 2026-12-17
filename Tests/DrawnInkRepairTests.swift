import XCTest
@testable import AWIeffect

final class DrawnInkRepairTests: XCTestCase {
    private let side = 81, mid = 40

    /// The two visible tangent estimates disagree with the straight chord
    /// in opposite directions. A horizontal scan alone draws a bar at y = 2.
    private func bow(vertical: Bool, sign: Double, radius: Int, alpha: UInt8 = 255,
                     divided: Bool = false, hidden: UInt8 = 0) throws -> (patch: [UInt8], truth: [UInt8], mask: [UInt8]) {
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        var mask = [UInt8](repeating: 0, count: side * side)
        var truth = [UInt8](repeating: 255, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let u = (vertical ? y : x) - mid, v = (vertical ? x : y) - mid
                let delta = abs(Double(v) - sign * 0.014 * Double(u * u))
                let gray = UInt8((255 * min(1, max(0, delta - 0.5))).rounded())
                let i = y * side + x
                truth[i] = gray
                if u * u + v * v <= radius * radius && !(divided && u == 0) {
                    mask[i] = alpha
                    for c in 0..<4 { bytes[4 * i + c] = hidden }
                } else {
                    for c in 0..<3 { bytes[4 * i + c] = divided && u == 0 ? 255 : gray }
                }
            }
        }
        let patch = try XCTUnwrap(InkRepair.patch(bytes, mask: mask, width: side, height: side))
        for i in mask.indices {
            XCTAssertEqual(patch[4 * i + 3], mask[i])
            for c in 0..<3 { XCTAssertLessThanOrEqual(patch[4 * i + c], mask[i]) }
        }
        return (patch, truth, mask)
    }

    func testShortArcRecoversBothOrientationsWithoutDrawingASecondChord() throws {
        for vertical in [false, true] {
            for sign in [-1.0, 1.0] {
                let (patch, truth, mask) = try bow(vertical: vertical, sign: sign, radius: 10)
                let center = mid * side + mid
                let offset = Int(sign) * 2 * (vertical ? 1 : side)
                XCTAssertLessThan(patch[4 * center], 32)
                XCTAssertGreaterThan(patch[4 * (center + offset)], 220)
                var hits = 0, extra = 0
                for i in mask.indices where mask[i] > 0 && patch[i * 4] < 128 {
                    if truth[i] < 128 { hits += 1 } else { extra += 1 }
                }
                XCTAssertGreaterThanOrEqual(hits, 30)
                XCTAssertLessThanOrEqual(extra, 8)
            }
        }
    }

    func testFeatherAndMaskedPixelsDoNotChangeTheEstimatedArc() throws {
        let opaque = try bow(vertical: false, sign: 1, radius: 10)
        let partial = try bow(vertical: false, sign: 1, radius: 10, alpha: 135)
        let white = try bow(vertical: false, sign: 1, radius: 10, alpha: 135, hidden: 255)
        XCTAssertTrue(partial.patch == white.patch)
        for i in partial.mask.indices where partial.mask[i] > 0 {
            let expected = (Int(opaque.patch[4 * i]) * 135 + 127) / 255
            XCTAssertLessThanOrEqual(abs(Int(partial.patch[4 * i]) - expected), 1)
        }
    }

    func testNoArcAcrossSeparateSelectionsOrLongUnsupportedSpans() throws {
        let divided = try bow(vertical: false, sign: 1, radius: 10, divided: true)
        let center = mid * side + mid
        XCTAssertEqual(divided.patch[4 * center + 3], 0)
        for dx in [-2, -1, 1, 2] {
            XCTAssertGreaterThan(divided.patch[4 * (center + dx)], 220)
        }
        let wide = try bow(vertical: false, sign: 1, radius: 14)
        XCTAssertGreaterThan(wide.patch[4 * center], 220)
    }
}
