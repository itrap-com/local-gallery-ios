import Foundation
import XCTest
@testable import GalleryCore

final class IdentifierListTests: XCTestCase {
    func testInitDropsDuplicatesAndEmpties() {
        XCTAssertEqual(IdentifierList(ids: ["a", "", "b", "a"]).ids, ["a", "b"])
    }

    func testToggleAddsNewestFirst() {
        var list = IdentifierList(ids: ["a"])
        list.toggle(["b"])
        XCTAssertEqual(list.ids, ["b", "a"])
    }

    func testToggleRemovesWhenAllAreFavorites() {
        var list = IdentifierList(ids: ["a", "b", "c"])
        list.toggle(["a", "c"])
        XCTAssertEqual(list.ids, ["b"])
    }

    func testMixedSelectionFavoritesTheRest() {
        var list = IdentifierList(ids: ["a"])
        list.toggle(["a", "b", "b"])
        XCTAssertEqual(list.ids, ["b", "a"])
    }

    func testEmptyToggleChangesNothing() {
        var list = IdentifierList(ids: ["a"])
        list.toggle([])
        list.toggle([""])
        XCTAssertEqual(list.ids, ["a"])
    }

    func testRoundTrip() throws {
        let list = IdentifierList(ids: ["x", "y"])
        XCTAssertEqual(try IdentifierList.decode(list.encoded()), list)
    }

    /// Favorites and hidden items people already have are in this format, and an older Gallery has to
    /// be able to read what this one saves.
    func testTheFileFormatStaysTheSame() throws {
        let file = Data(#"{"ids":["A/L0/001","B/L0/001"],"version":1}"#.utf8)
        XCTAssertEqual(try IdentifierList.decode(file)?.ids, ["A/L0/001", "B/L0/001"])
        let saved = try JSONSerialization.jsonObject(with: IdentifierList(ids: ["A/L0/001"]).encoded()) as? [String: Any]
        XCTAssertEqual(saved?.count, 2)
        XCTAssertEqual(saved?["version"] as? Int, 1)
        XCTAssertEqual(saved?["ids"] as? [String], ["A/L0/001"])
    }

    func testLookupsFollowEveryChange() {
        var list = IdentifierList(ids: ["a", "b"])
        let removal = list.remove(["a"])
        XCTAssertFalse(list.contains("a"))
        list.undo(removal)
        XCTAssertTrue(list.contains("a"))
        let addition = list.add(["c"])
        XCTAssertTrue(list.contains("c"))
        list.replace(["c": "d"])
        XCTAssertFalse(list.contains("c"))
        XCTAssertTrue(list.contains("d"))
        list.undo(addition)
        XCTAssertEqual(list.ids.filter(list.contains), list.ids)
        XCTAssertFalse(IdentifierList().contains(""))
    }

    func testNewerFormatIsNotRead() throws {
        let data = Data(#"{"version":99,"ids":["x"]}"#.utf8)
        XCTAssertNil(try IdentifierList.decode(data))
    }

    func testDamagedDataThrows() {
        XCTAssertThrowsError(try IdentifierList.decode(Data("not json".utf8)))
    }

    func testNewerFormatIsRecognisedWhateverItLooksLike() throws {
        // A newer Gallery's file must be left alone, not mistaken for a damaged one.
        XCTAssertNil(try IdentifierList.decode(Data(#"{"version":2,"groups":[{"x":1}]}"#.utf8)))
    }

    func testUndoBringsBackTheExactOrder() {
        let start = IdentifierList(ids: ["a", "b", "c", "d"])
        var list = start
        list.undo(list.remove(["b", "d"]))
        XCTAssertEqual(list, start)
        list.undo(list.toggle(["x", "b"]))
        XCTAssertEqual(list, start, "b was already in the list and must stay")
        list.undo(list.toggle(["a", "b", "c", "d"]))
        XCTAssertEqual(list, start)
    }

    func testUndoKeepsLaterChangesToOtherItems() {
        var list = IdentifierList(ids: ["a", "b"])
        let change = list.remove(["a"])
        list.add(["z"])
        list.undo(change)
        XCTAssertEqual(Set(list.ids), ["a", "b", "z"])
        XCTAssertEqual(list.ids.count, 3)
    }

    func testUndoDoesNotRepeatAnItemThatCameBackAnotherWay() {
        var list = IdentifierList(ids: ["a", "b"])
        let change = list.remove(["a"])
        list.add(["a"])
        list.undo(change)
        XCTAssertEqual(list.ids, ["a", "b"])
    }

    func testAddingNothingNewIsAnEmptyChange() {
        var list = IdentifierList(ids: ["a"])
        XCTAssertTrue(list.add(["a", ""]).isEmpty)
        XCTAssertTrue(list.remove(["q"]).isEmpty)
    }

    func testReplacingADeletedCopyKeepsItsPlace() {
        var list = IdentifierList(ids: ["x", "copy", "y"])
        list.replace(["copy": "kept"])
        XCTAssertEqual(list.ids, ["x", "kept", "y"])
        list.replace(["y": "kept"])
        XCTAssertEqual(list.ids, ["x", "kept"], "a kept copy that is already there isn't repeated")
    }
}
