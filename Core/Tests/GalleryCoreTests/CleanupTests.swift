import Foundation
import XCTest
@testable import GalleryCore

/// Grouping, keeping, marking and the last check before deleting. The Android app's
/// DuplicateGroupingTest, PerceptualClusteringTest and DedupSelectionTest cover the same ground.
final class CleanupTests: XCTestCase {
    // MARK: Which copy stays

    func testTheOldestCopyStays() {
        let groups = exact([item("c", date: 30), item("a", date: 10), item("b", date: 20)])
        XCTAssertEqual(groups.map(\.keptID), ["a"])
        XCTAssertEqual(groups[0].others.map(\.id), ["b", "c"])
    }

    func testUnknownDatesSortLastAndTiesUseTheIdentifier() {
        XCTAssertEqual(exact([item("a"), item("z", date: 5)])[0].keptID, "z")
        XCTAssertEqual(exact([item("y"), item("x")])[0].keptID, "x")
        XCTAssertEqual(exact([item("z", date: 5), item("a", date: 5)])[0].keptID, "a")
    }

    func testACopyThatCarriesMoreStaysEvenWhenItIsNewer() {
        let plain = item("old", date: 1)
        let live = item("live", date: 2, worth: .motion)
        let filed = item("filed", date: 3, worth: .inAlbum)
        let favorite = item("favorite", date: 4, worth: .favorite)
        let groups = exact([plain, live, filed, favorite])
        XCTAssertEqual(groups[0].copies.map(\.id), ["favorite", "filed", "live", "old"])
    }

    func testTheSharpestSimilarPictureStays() {
        let groups = similar([(item("small", date: 1, pixels: 1_000), 0), (item("full", date: 2, pixels: 12_000), 0)])
        XCTAssertEqual(groups[0].keptID, "full")
    }

    // MARK: Exact groups

    func testDifferentContentIsNeverGrouped() {
        XCTAssertTrue(CopyGrouping.exact([item("a"), item("b")], fingerprint: \.id).isEmpty)
    }

    func testItemsWithoutAFingerprintAreLeftOut() {
        let groups = CopyGrouping.exact([item("a"), item("b"), item("c")]) { $0.id == "c" ? nil : "same" }
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["a", "b"]])
    }

    func testGroupsThatFreeTheMostComeFirst() {
        let items = [
            item("small1", date: 1, bytes: 50), item("small2", date: 2, bytes: 50),
            item("big1", date: 1, bytes: 100), item("big2", date: 2, bytes: 100), item("big3", date: 3, bytes: 100),
        ]
        let groups = CopyGrouping.exact(items) { String($0.id.prefix(3)) }
        XCTAssertEqual(groups.map(\.id), ["big1", "small1"])
        XCTAssertEqual(groups.map(\.reclaimableBytes), [200, 50])
    }

    // MARK: Similar groups

    func testNothingSimilarMakesNoGroup() {
        XCTAssertEqual(similar([]), [])
        XCTAssertEqual(similar([(item("a"), 0), (item("b"), 100)]), [])
    }

    func testEveryMemberIsSimilarToTheCopyThatStays() {
        // a~b and b~c, but not a~c. Android chains all three; here c is not offered for deletion in
        // favour of a, which it doesn't resemble.
        XCTAssertTrue(look(0).isSimilar(to: look(18)))
        XCTAssertTrue(look(18).isSimilar(to: look(36)))
        XCTAssertFalse(look(0).isSimilar(to: look(36)))
        let groups = similar([(item("a", date: 1), 0), (item("b", date: 2), 18), (item("c", date: 3), 36)])
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["a", "b"]])
    }

    func testAnItemJoinsOnlyOneGroup() {
        let items = (0..<40).map { (item("i\($0)", date: Double($0)), $0 % 4 * 10) }
        let ids = similar(items).flatMap { $0.copies.map(\.id) }
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertEqual(ids.count, 40)
    }

    func testCancellingStopsTheComparison() {
        let items = [0, 40, 80, 120].map { (item: item("i\($0)"), look: look($0)) }
        var questions = 0
        XCTAssertNil(CopyGrouping.similar(items) {
            questions += 1
            return questions == 3
        })
        XCTAssertEqual(questions, 3, "asked again for every photo, and not after the answer")
    }

    func testGroupsWithoutSizesStartWithTheMostCopiesThenTheNewest() {
        let groups = similar([
            (item("a1", date: 1), 0), (item("a2", date: 2), 0),
            (item("z1", date: 8), 100), (item("z2", date: 9), 100),
            (item("m1", date: 3), 150), (item("m2", date: 4), 150), (item("m3", date: 5), 150),
        ])
        XCTAssertEqual(groups.map(\.id), ["m1", "z1", "a1"])
    }

    func testSizesThatArriveLaterDoNotMoveTheGroups() {
        var review = CleanupReview(groups: similar([
            (item("a1", date: 5), 0), (item("a2", date: 6), 0), (item("b1", date: 1), 100), (item("b2", date: 2), 100),
        ]))
        review.setSizes(["a2": 10, "b2": 900, "elsewhere": 1])
        XCTAssertEqual(review.groups.map(\.id), ["a1", "b1"])
        XCTAssertEqual(review.groups[1].others[0].byteCount, 900)
        XCTAssertNil(review.groups[1].copies[0].byteCount, "a size that couldn't be read stays unknown")
    }

    // MARK: Review

    func testIdenticalCopiesStartMarkedAndSimilarOnesDoNot() {
        XCTAssertEqual(CleanupReview(groups: threeCopies(), areIdentical: true).marked, ["b", "c"])
        XCTAssertEqual(CleanupReview(groups: threeCopies()).marked, [])
    }

    func testKeepingAnotherCopySwapsTheTwo() {
        var review = CleanupReview(groups: threeCopies(), areIdentical: true)
        review.keep("b", in: "a")
        XCTAssertEqual(review.groups[0].keptID, "b")
        XCTAssertEqual(review.marked, ["a", "c"])
        XCTAssertEqual(review.groups[0].id, "a", "the group keeps its identity")
    }

    /// "Keep This" on a similar photo that was selected. The one that stayed until now is another
    /// photo, and the owner never selected it.
    func testKeepingAnotherSimilarPhotoMarksNothingNew() {
        var review = CleanupReview(groups: threeCopies())
        review.toggle("b", in: "a")
        review.keep("b", in: "a")
        XCTAssertEqual(review.groups[0].keptID, "b")
        XCTAssertEqual(review.marked, [])

        review = CleanupReview(groups: threeCopies())
        review.setOthersMarked(true)
        review.keep("b", in: "a")
        XCTAssertEqual(review.marked, ["c"], "only what the owner selected stays selected")
    }

    func testKeepingASkippedCopyMarksNothingNew() {
        var review = CleanupReview(groups: threeCopies(), areIdentical: true)
        review.toggle("c", in: "a")
        review.keep("c", in: "a")
        XCTAssertEqual(review.marked, ["b"])
    }

    func testTheKeptCopyCannotBeMarked() {
        var review = CleanupReview(groups: threeCopies())
        review.toggle("a", in: "a")
        review.toggle("stranger", in: "a")
        review.toggle("b", in: "no such group")
        review.keep("stranger", in: "a")
        XCTAssertEqual(review, CleanupReview(groups: threeCopies()))
        review.setOthersMarked(true)
        XCTAssertEqual(review.state(of: "a", in: review.groups[0]), .kept)
        XCTAssertFalse(review.marked.contains("a"))
    }

    func testMarkingOneGroupLeavesTheOthers() {
        var review = CleanupReview(groups: twoGroups())
        review.setOthersMarked(true, in: "x")
        XCTAssertEqual(review.marked, ["y"])
        review.setOthersMarked(true)
        XCTAssertEqual(review.marked, ["b", "c", "y"])
        review.setOthersMarked(false, in: "a")
        XCTAssertEqual(review.marked, ["y"])
    }

    func testTotalsCountOnlyMarkedCopiesAndAdmitUnknownSizes() {
        var review = CleanupReview(groups: exact([
            item("a", date: 1, bytes: 100), item("b", date: 2, bytes: 30), item("c", date: 3, bytes: nil),
        ]), areIdentical: true)
        XCTAssertEqual(review.markedCount(), 2)
        XCTAssertEqual(review.markedSize(), SizeTotal(bytes: 30, isComplete: false))
        review.toggle("c", in: "a")
        XCTAssertEqual(review.markedSize(in: "a"), SizeTotal(bytes: 30, isComplete: true))
        XCTAssertEqual(review.markedSize(in: "other"), SizeTotal())
    }

    // MARK: When the library changes

    func testForgettingTheKeptCopyKeepsTheNextBestAndClearsTheGroup() {
        var review = CleanupReview(groups: twoGroups(), areIdentical: true)
        review.forget(["a"])
        XCTAssertEqual(review.groups.map(\.keptID), ["b", "x"])
        XCTAssertEqual(review.marked, ["y"], "the other group isn't touched")
    }

    func testForgettingAnotherCopyKeepsTheSelection() {
        var review = CleanupReview(groups: threeCopies(), areIdentical: true)
        review.forget(["b"])
        XCTAssertEqual(review.groups[0].keptID, "a")
        XCTAssertEqual(review.marked, ["c"])
    }

    /// B and C both look like A, but not like each other. The owner marks C because A stays. When A is
    /// gone, C must not be deleted in favour of B, however often the owner taps Delete.
    func testAPhotoIsNotDeletedForOneItDoesNotResemble() {
        XCTAssertFalse(look(0).isSimilar(to: look(40)))
        var review = CleanupReview(groups: similar([
            (item("A", date: 1), 20), (item("B", date: 2), 0), (item("C", date: 3), 40),
        ]))
        XCTAssertEqual(review.groups.map { $0.copies.map(\.id) }, [["A", "B", "C"]])
        review.toggle("C", in: "A")
        let now = stamps("B", "C")
        XCTAssertEqual(review.plan(stamps: now).deletions, [])
        XCTAssertEqual(review.plan(stamps: now).changedGroups, 1)
        review.forget(["A"])
        XCTAssertEqual(review.plan(stamps: now), CleanupPlan())
    }

    func testAGroupOfOneIsFinished() {
        var review = CleanupReview(groups: twoGroups(), areIdentical: true)
        review.forget(["b", "c"])
        XCTAssertEqual(review.groups.map(\.id), ["x"])
        XCTAssertEqual(review.marked, ["y"])
        review.forget(["x"])
        XCTAssertEqual(review.groups, [])
        XCTAssertEqual(review.marked, [])
    }

    // MARK: The plan

    func testThePlanNamesTheCopyThatStays() {
        var review = CleanupReview(groups: twoGroups(), areIdentical: true)
        review.keep("y", in: "x")
        let plan = review.plan(stamps: stamps("a", "b", "c", "x", "y"))
        XCTAssertEqual(plan.deletions, ["b", "c", "x"])
        XCTAssertEqual(plan.keptCopies, ["b": "a", "c": "a", "x": "y"])
        XCTAssertEqual(plan.changedGroups, 0)
        let one = review.plan(for: "x", stamps: stamps("a", "b", "c", "x", "y"))
        XCTAssertEqual(one.deletions, ["x"], "deleting in one group leaves the others alone")
        XCTAssertEqual(one.keptCopies, ["x": "y"])
    }

    func testNothingIsDeletedWhenTheKeptCopyIsGone() {
        let review = CleanupReview(groups: threeCopies(), areIdentical: true)
        let plan = review.plan(stamps: stamps("b", "c"))
        XCTAssertEqual(plan.deletions, [])
        XCTAssertEqual(plan.changedGroups, 1)
    }

    func testAGroupThatChangedSinceTheScanIsLeftAlone() {
        let review = CleanupReview(groups: twoGroups(), areIdentical: true)
        var now = stamps("a", "b", "c", "x", "y")
        now["a"] = 99
        XCTAssertEqual(review.plan(stamps: now).deletions, ["y"])
        XCTAssertEqual(review.plan(stamps: now).changedGroups, 1)
        now = stamps("a", "b", "c", "x", "y")
        now["y"] = 99
        XCTAssertEqual(review.plan(stamps: now).deletions, ["b", "c"])
    }

    func testCopiesThatAreAlreadyGoneAreNotAskedForAgain() {
        let review = CleanupReview(groups: threeCopies(), areIdentical: true)
        let plan = review.plan(stamps: stamps("a", "c"))
        XCTAssertEqual(plan.deletions, ["c"])
        XCTAssertEqual(plan.changedGroups, 0)
    }

    func testAnEmptyReviewPlansNothing() {
        XCTAssertEqual(CleanupReview().plan(stamps: [:]), CleanupPlan())
        XCTAssertEqual(CleanupReview(groups: threeCopies()).plan(stamps: stamps("a", "b", "c")), CleanupPlan())
    }

    // MARK: Cache

    func testTheCacheRemembersUntilTheItemChanges() {
        var cache = ScanCache()
        cache.update("a", stamp: 5) { $0.opening = "o" }
        cache.update("a", stamp: 5) { $0.content = "c" }
        XCTAssertEqual(cache.entry(for: "a", stamp: 5)?.opening, "o")
        XCTAssertEqual(cache.entry(for: "a", stamp: 5)?.content, "c")
        XCTAssertNil(cache.entry(for: "a", stamp: 6))
        cache.update("a", stamp: 6) { $0.content = "new" }
        XCTAssertNil(cache.entry(for: "a", stamp: 6)?.opening, "nothing survives from the old version")
    }

    func testAnUnknownStampIsNeverCached() {
        var cache = ScanCache()
        cache.update("a", stamp: 0) { $0.content = "c" }
        XCTAssertNil(cache.entry(for: "a", stamp: 0))
        XCTAssertTrue(cache.entries.isEmpty)
    }

    func testTheCacheDropsItemsGalleryNoLongerSees() {
        var cache = ScanCache()
        cache.update("a", stamp: 1) { $0.byteCount = 1 }
        cache.update("b", stamp: 1) { $0.byteCount = 2 }
        cache.keepOnly(["b"])
        XCTAssertEqual(Array(cache.entries.keys), ["b"])
    }

    func testTheCacheRoundTripsAndStartsOverWhenUnreadable() throws {
        var cache = ScanCache()
        cache.update("a", stamp: 12_345.678) { entry in
            entry.opening = "o"
            entry.byteCount = 5_000_000_000
            entry.look = PictureLook(brighter: .init(.max, 0, 1, 2), darker: .zero, red: 255, green: 0, blue: 7, aspect: 0.75)
        }
        XCTAssertEqual(ScanCache.decode(try cache.encoded()), cache)
        XCTAssertEqual(ScanCache.decode(Data("junk".utf8)), ScanCache())
    }

    /// Hashes from another version may be computed differently, so they are never compared with new ones.
    func testACacheFromAnotherVersionStartsOver() throws {
        var cache = ScanCache()
        cache.update("a", stamp: 1) { $0.content = "c" }
        let file = String(decoding: try cache.encoded(), as: UTF8.self)
        let version = #""version":\#(ScanCache.formatVersion)"#
        XCTAssertTrue(file.contains(version))
        let other = file.replacingOccurrences(of: version, with: #""version":99"#)
        XCTAssertEqual(ScanCache.decode(Data(other.utf8)), ScanCache())
    }

    // MARK: Helpers

    private func item(
        _ id: String, date: Double? = nil, pixels: Int = 0, worth: CopyWorth = [], bytes: Int64? = 10
    ) -> CopyCandidate {
        CopyCandidate(id: id, date: date, stamp: 1, pixelCount: pixels, worth: worth, byteCount: bytes)
    }

    /// Two of these share 100 minus the difference of their numbers out of 100 clear cells, so
    /// numbers up to 33 apart are similar.
    private func look(_ first: Int) -> PictureLook {
        PictureLook(brighter: scatteredCells(first..<(first + 100)), darker: .zero)
    }

    private func exact(_ items: [CopyCandidate]) -> [CopyGroup] {
        CopyGrouping.exact(items) { _ in "same" }
    }

    private func similar(_ items: [(CopyCandidate, Int)]) -> [CopyGroup] {
        CopyGrouping.similar(items.map { item, first in
            var item = item
            item.byteCount = nil
            return (item: item, look: look(first))
        }) ?? []
    }

    private func threeCopies() -> [CopyGroup] {
        exact([item("a", date: 1), item("b", date: 2), item("c", date: 3)])
    }

    private func twoGroups() -> [CopyGroup] {
        threeCopies() + exact([item("x", date: 1), item("y", date: 2)])
    }

    private func stamps(_ ids: String...) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
    }
}
