import XCTest
@testable import GalleryCore

/// Suggesting the sharpest of several tries at one shot. The limits come from blurred and edited versions of
/// Copydays photos, which `docs/adr/IOS-0001` lists.
final class SharpnessTests: XCTestCase {
    func testBlurLowersSharpnessAndLightDoesnt() throws {
        let sharp = try XCTUnwrap(Sharpness.measure(gray: scene(), width: 64, height: 64))
        let blurred = try XCTUnwrap(Sharpness.measure(gray: blur(scene()), width: 64, height: 64))
        let darker = try XCTUnwrap(Sharpness.measure(gray: scene().map { UInt8(Double($0) * 0.6) }, width: 64, height: 64))
        XCTAssertTrue(Sharpness.isClearlySharper(sharp, than: blurred))
        XCTAssertFalse(Sharpness.isClearlySharper(sharp, than: darker))
        XCTAssertFalse(Sharpness.isClearlySharper(darker, than: sharp))
    }

    func testNothingToMeasure() {
        XCTAssertNil(Sharpness.measure(gray: [UInt8](repeating: 90, count: 64 * 64), width: 64, height: 64), "no edges")
        XCTAssertNil(Sharpness.measure(gray: [UInt8](repeating: 90, count: 8 * 8), width: 8, height: 8), "too small")
        XCTAssertNil(Sharpness.measure(gray: [1, 2, 3], width: 64, height: 64), "wrong count")
    }

    func testTheClearlySharpestIsSuggested() {
        let group = similarGroup()
        XCTAssertEqual(group.keptID, "a")
        let result = CopyGrouping.preferringSharpest([group], sharpness: ["a": 0.5, "b": 0.8, "c": 0.6], looks: looks)[0]
        XCTAssertEqual(result.keptID, "b")
        XCTAssertEqual(result.copies.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(result.id, "a", "the group keeps its identity")
        XCTAssertEqual(result.sharpestID, "b")
        XCTAssertEqual(result.lessSharpIDs, ["a", "c"])
    }

    func testNearlyAsSharpChangesNothing() {
        let result = CopyGrouping.preferringSharpest([similarGroup()], sharpness: ["a": 0.5, "b": 0.8, "c": 0.75], looks: looks)[0]
        XCTAssertEqual(result.keptID, "a")
        XCTAssertNil(result.sharpestID)
        XCTAssertEqual(result.lessSharpIDs, ["a"])
    }

    func testUnknownSharpnessChangesNothing() {
        let group = similarGroup()
        XCTAssertEqual(CopyGrouping.preferringSharpest([group], sharpness: ["a": 0.5, "b": 0.8], looks: looks), [group])
    }

    /// A favorite stays suggested, and is not called the sharpest when it isn't.
    func testAFavoriteStays() {
        let group = similarGroup(favorite: "a")
        let result = CopyGrouping.preferringSharpest([group], sharpness: ["a": 0.5, "b": 0.8, "c": 0.6], looks: looks)[0]
        XCTAssertEqual(result.keptID, "a")
        XCTAssertEqual(result.sharpestID, "b")
        XCTAssertEqual(result.lessSharpIDs, ["a", "c"])
    }

    /// The sharpest only stays when it looks like every other photo in the group.
    func testTheSharpestHasToLookLikeTheRest() {
        var apart = looks
        apart["b"] = look(60)
        let result = CopyGrouping.preferringSharpest([similarGroup()], sharpness: ["a": 0.5, "b": 0.8, "c": 0.6], looks: apart)[0]
        XCTAssertEqual(result.keptID, "a")
        XCTAssertEqual(result.sharpestID, "b")
    }

    func testEditsAreNamedFromTheSuggestedPhoto() throws {
        let edits = [PossibleEdit(first: 1, second: 0, orientation: .turnedLeft)]
        let items = [
            (item: CopyCandidate(id: "kept", date: 0, pixelCount: 12), look: look(0)),
            (item: CopyCandidate(id: "turned", date: 86_400, pixelCount: 4), look: look(90)),
        ]
        let group = try XCTUnwrap(CopyGrouping.similar(items, edits: edits)?.first)
        XCTAssertEqual(group.keptID, "kept")
        XCTAssertEqual(group.edits, ["turned": .turnedRight], "turned left to make the kept one, so it is the kept one turned right")
    }

    // MARK: Helpers

    private let looks = ["a": look(0), "b": look(5), "c": look(8)]

    private func similarGroup(favorite: String? = nil) -> CopyGroup {
        let ids = ["a", "b", "c"]
        let items = ids.enumerated().map { index, id in
            (item: CopyCandidate(id: id, date: Double(index), worth: id == favorite ? .favorite : []), look: looks[id]!)
        }
        return CopyGrouping.similar(items)![0]
    }

    /// Light squares on a dark ground, 8 pixels each.
    private func scene() -> [UInt8] {
        (0..<(64 * 64)).map { i in (i % 64 / 8 + i / 64 / 8) % 2 == 0 ? 200 : 40 }
    }

    private func blur(_ gray: [UInt8]) -> [UInt8] {
        (0..<(64 * 64)).map { i in
            let (x, y) = (i % 64, i / 64)
            var sum = 0
            var count = 0
            for dy in -2...2 {
                for dx in -2...2 where (0..<64).contains(x + dx) && (0..<64).contains(y + dy) {
                    sum += Int(gray[(y + dy) * 64 + x + dx])
                    count += 1
                }
            }
            return UInt8(sum / count)
        }
    }
}

/// Two of these share 100 minus the difference of their numbers out of 100 clear cells.
private func look(_ first: Int) -> PictureLook {
    PictureLook(brighter: scatteredCells(first..<(first + 100)), darker: .zero)
}
