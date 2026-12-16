import Foundation
import XCTest
@testable import GalleryCore

/// Collections, settings, derived views and slideshow steps.
final class OrganizationTests: XCTestCase {
    // MARK: Collections

    func testNamesAreCleanedAsOnAndroid() {
        XCTAssertEqual(CollectionShelf.cleanName("  Summer \n  2024 "), "Summer 2024")
        XCTAssertNil(CollectionShelf.cleanName(" \t\n"))
        XCTAssertEqual(CollectionShelf.cleanName(String(repeating: "a", count: 200))?.count, 80)
        XCTAssertEqual(CollectionShelf.cleanName(String(repeating: "a", count: 79) + " b")?.count, 79)
    }

    func testTheMostRecentlyChangedCollectionComesFirst() {
        var shelf = CollectionShelf()
        shelf.create(named: "One", id: "1")
        shelf.create(named: "Two", id: "2")
        XCTAssertEqual(shelf.collections.map(\.id), ["2", "1"])
        shelf.add(["photo"], to: "1")
        XCTAssertEqual(shelf.collections.map(\.id), ["1", "2"])
        shelf.rename("2", to: "Two again")
        XCTAssertEqual(shelf.collections.map(\.name), ["Two again", "One"])
    }

    func testBlankNamesAndRepeatedIdentifiersAreRefused() {
        var shelf = CollectionShelf()
        XCTAssertNil(shelf.create(named: "  "))
        XCTAssertEqual(shelf.create(named: "One", id: "1"), "1")
        XCTAssertNil(shelf.create(named: "Other", id: "1"))
        shelf.rename("1", to: "   ")
        XCTAssertEqual(shelf["1"]?.name, "One")
    }

    func testAddingIsRepeatableAndUndoable() {
        var shelf = CollectionShelf()
        shelf.create(named: "One", items: ["a"], id: "1")
        let change = shelf.add(["a", "b"], to: "1")
        XCTAssertEqual(shelf["1"]?.items.ids, ["b", "a"])
        XCTAssertEqual(change.added, ["b"], "a was already there")
        shelf.undo(change, in: "1")
        XCTAssertEqual(shelf["1"]?.items.ids, ["a"])
        XCTAssertTrue(shelf.add(["x"], to: "missing").isEmpty)
    }

    func testDeletedItemsLeaveEveryCollection() {
        var shelf = CollectionShelf()
        shelf.create(named: "One", items: ["a", "b"], id: "1")
        shelf.create(named: "Two", items: ["b"], id: "2")
        shelf.forget(["b"])
        XCTAssertEqual(shelf["1"]?.items.ids, ["a"])
        XCTAssertEqual(shelf["2"]?.items.ids, [])
        XCTAssertEqual(shelf.collections.map(\.id), ["2", "1"], "forgetting is not a change the owner made")
    }

    func testTheKeptCopyTakesADuplicatesPlace() {
        var shelf = CollectionShelf()
        shelf.create(named: "One", items: ["x", "copy"], id: "1")
        shelf.create(named: "Two", items: ["kept"], id: "2")
        shelf.replace(["copy": "kept"])
        XCTAssertEqual(shelf["1"]?.items.ids, ["x", "kept"])
        XCTAssertEqual(shelf["2"]?.items.ids, ["kept"])
    }

    func testCollectionsRoundTripInOrder() throws {
        var shelf = CollectionShelf()
        shelf.create(named: "One", items: ["a", "b"], id: "1")
        shelf.create(named: "Two", id: "2")
        XCTAssertEqual(try CollectionShelf.decode(shelf.encoded()), shelf)
        XCTAssertNil(try CollectionShelf.decode(Data(#"{"version":2}"#.utf8)))
        XCTAssertThrowsError(try CollectionShelf.decode(Data("{}".utf8)))
        let file = #"{"version":1,"collections":[{"id":"2","name":"Two","items":[]},{"id":"1","name":"One","items":["a","b"]}]}"#
        XCTAssertEqual(try CollectionShelf.decode(Data(file.utf8)), shelf, "the format people's collections are saved in")
    }

    /// They can look just like this version's files. Only the number says that something in them may
    /// mean something else, so they are neither read nor written over.
    func testFilesFromANewerGalleryAreNotRead() throws {
        XCTAssertNil(try CollectionShelf.decode(Data(#"{"version":2,"collections":[]}"#.utf8)))
        XCTAssertNil(try GallerySettings.decode(Data(#"{"version":2,"columns":5}"#.utf8)))
    }

    // MARK: Settings

    func testEverySettingIsSaved() throws {
        var settings = GallerySettings()
        settings.columns = 6
        settings.order = .recentlyChanged
        settings.showsMonthHeaders = false
        settings.showsVideoLength = false
        settings.hidesScreenshots = true
        settings.startTab = .search
        settings.reopensLastTab = true
        settings.lastTab = .albums
        settings.slideshowSeconds = 10
        let defaults = Mirror(reflecting: GallerySettings()).children.map { "\($0.value)" }
        let changed = Mirror(reflecting: settings).children.map { "\($0.value)" }
        for (before, after) in zip(defaults, changed) {
            XCTAssertNotEqual(before, after, "a setting left at its default proves nothing here")
        }
        XCTAssertEqual(try GallerySettings.decode(settings.encoded()), settings)
    }

    func testUnknownOrMissingValuesFallBackToDefaults() throws {
        let data = Data(#"{"version":1,"order":"sideways","columns":40,"slideshowSeconds":0,"showsVideoLength":false}"#.utf8)
        let settings = try XCTUnwrap(try GallerySettings.decode(data))
        XCTAssertEqual(settings.order, .newestFirst)
        XCTAssertEqual(settings.columns, 7, "out of range is brought back into it")
        XCTAssertEqual(settings.slideshowSeconds, 5)
        XCTAssertFalse(settings.showsVideoLength)
        XCTAssertTrue(settings.showsMonthHeaders)
    }

    func testColumnsStayInRange() {
        var settings = GallerySettings()
        settings.columns = 1
        XCTAssertEqual(settings.columns, 2)
        settings.columns += 100
        XCTAssertEqual(settings.columns, 7)
    }

    func testTheOpeningTab() {
        var settings = GallerySettings()
        settings.startTab = .albums
        settings.lastTab = .search
        XCTAssertEqual(settings.openingTab, .albums)
        settings.reopensLastTab = true
        XCTAssertEqual(settings.openingTab, .search)
    }

    // MARK: Derived views

    func testOnThisDayIsTheSameDayInEarlierYears() {
        let now = date(2026, 9, 2)
        XCTAssertTrue(contains(.onThisDay, date(2024, 9, 2, hour: 23), now: now))
        XCTAssertFalse(contains(.onThisDay, date(2026, 9, 2), now: now), "this year isn't a memory")
        XCTAssertFalse(contains(.onThisDay, date(2024, 9, 3), now: now))
        XCTAssertFalse(contains(.onThisDay, date(2024, 10, 2), now: now))
        XCTAssertFalse(contains(.onThisDay, nil, now: now))
    }

    /// The Japanese calendar counts years again from 1 with every era, so 2019 is both 31 and 1.
    func testOnThisDayFindsEveryYearInEveryCalendar() {
        for identifier in [Calendar.Identifier.gregorian, .japanese, .buddhist] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = monday.timeZone
            let years = (1985...2027).filter { year in
                let item = MediaFacts(date: date(year, 9, 2, hour: 9), isVideo: false, width: 1, height: 1, duration: 0)
                return DerivedView.onThisDay.contains(item, now: date(2026, 9, 2, hour: 12), calendar: calendar)
            }
            XCTAssertEqual(years, Array(1985...2025), "\(identifier)")
        }
    }

    func testDateSpans() {
        let now = date(2026, 9, 2, hour: 12) // a Wednesday
        XCTAssertTrue(contains(.thisWeek, date(2026, 8, 31), now: now))
        XCTAssertFalse(contains(.thisWeek, date(2026, 8, 30), now: now), "weeks start on Monday in this calendar")
        XCTAssertTrue(contains(.thisWeek, date(2026, 9, 6, hour: 23), now: now))
        XCTAssertFalse(contains(.thisMonth, date(2026, 8, 31), now: now))
        XCTAssertTrue(contains(.thisYear, date(2026, 1, 1), now: now))
        XCTAssertFalse(contains(.thisYear, date(2025, 12, 31, hour: 23), now: now))
        XCTAssertTrue(contains(.last30Days, date(2026, 8, 4), now: now))
        XCTAssertFalse(contains(.last30Days, date(2026, 8, 2), now: now))
        XCTAssertEqual(
            RecentSpan.today.interval(now: now, calendar: monday),
            DateInterval(start: date(2026, 9, 2), end: date(2026, 9, 3))
        )
        XCTAssertFalse(contains(.last30Days, date(2027, 1, 1), now: now), "a wrong clock isn't recent")
    }

    func testShapesUseAndroidsLimits() {
        XCTAssertEqual(MediaShape(width: 4000, height: 3000), .landscape)
        XCTAssertEqual(MediaShape(width: 3000, height: 4000), .portrait)
        XCTAssertEqual(MediaShape(width: 1000, height: 1040), .square)
        XCTAssertEqual(MediaShape(width: 1920, height: 1080), .landscape)
        XCTAssertEqual(MediaShape(width: 2350, height: 1000), .panorama)
        XCTAssertEqual(MediaShape(width: 1000, height: 5000), .panorama)
        XCTAssertNil(MediaShape(width: 0, height: 100))
    }

    func testLengthsUseAndroidsLimits() {
        XCTAssertEqual(ClipLength(seconds: 29.9), .short)
        XCTAssertNil(ClipLength(seconds: 30))
        XCTAssertNil(ClipLength(seconds: 299))
        XCTAssertEqual(ClipLength(seconds: 300), .long)
        XCTAssertNil(ClipLength(seconds: 0))
    }

    func testEachViewShowsItsOwnShapeOrLength() {
        func views(_ width: Int, _ height: Int, seconds: Double = 0) -> [DerivedView] {
            let item = MediaFacts(date: nil, isVideo: seconds > 0, width: width, height: height, duration: seconds)
            return DerivedView.allCases.filter { $0.contains(item, now: Date(), calendar: monday) }
        }
        XCTAssertEqual(views(3000, 4000), [.portraits])
        XCTAssertEqual(views(4000, 3000), [.landscapes])
        XCTAssertEqual(views(1000, 1000), [.squares])
        XCTAssertEqual(views(0, 0, seconds: 10), [.shortClips])
        XCTAssertEqual(views(0, 0, seconds: 60), [])
        XCTAssertEqual(views(0, 0, seconds: 600), [.longVideos])
    }

    func testPhotosHaveNoLength() {
        let photo = MediaFacts(date: nil, isVideo: false, width: 10, height: 10, duration: 5)
        XCTAssertFalse(DerivedView.shortClips.contains(photo, now: Date(), calendar: monday))
        XCTAssertTrue(DerivedView.squares.contains(photo, now: Date(), calendar: monday))
    }

    // MARK: Slideshow: the same rules as the Android app's SlideshowController

    func testSlideshowPlaysTheListInOrder() {
        var order = SlideshowOrder(count: 3, start: 1)
        XCTAssertEqual(order.current, 1)
        XCTAssertTrue(order.advance(loops: false))
        XCTAssertEqual(order.current, 2)
        XCTAssertFalse(order.advance(loops: false), "the last slide ends it")
        XCTAssertEqual(order.current, 2)
        XCTAssertTrue(order.advance(loops: true))
        XCTAssertEqual(order.current, 0)
    }

    func testSlideshowGoesBack() {
        var order = SlideshowOrder(count: 3, start: 1)
        order.goBack(loops: false)
        order.goBack(loops: false)
        XCTAssertEqual(order.current, 0, "the first slide stays when not looping")
        order.goBack(loops: true)
        XCTAssertEqual(order.current, 2)
    }

    func testSlideshowStartStaysInsideTheList() {
        XCTAssertEqual(SlideshowOrder(count: 3, start: 9).current, 2)
        XCTAssertEqual(SlideshowOrder(count: 3, start: -1).current, 0)
        var empty = SlideshowOrder(count: 0, start: 4)
        XCTAssertEqual(empty.current, 0)
        XCTAssertFalse(empty.advance(loops: true))
        empty.setShuffled(true)
        XCTAssertFalse(empty.isShuffled)
    }

    func testShuffleKeepsTheCurrentSlideAndPlaysEveryOtherOnce() {
        var order = SlideshowOrder(count: 50, start: 20)
        var generator = SplitMix(state: 7)
        order.setShuffled(true, using: &generator)
        XCTAssertEqual(order.current, 20)
        var played = [order.current]
        while order.advance(loops: false) {
            played.append(order.current)
        }
        XCTAssertEqual(played.sorted(), Array(0..<50))
        XCTAssertNotEqual(played, [20] + Array(0..<20) + Array(21..<50))

        let last = order.current
        order.setShuffled(false)
        XCTAssertEqual(order.current, last, "the slide on screen stays when shuffle is turned off")
    }

    // MARK: Helpers

    private var monday: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        monday.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func contains(_ view: DerivedView, _ date: Date?, now: Date) -> Bool {
        let item = MediaFacts(date: date, isVideo: false, width: 1, height: 1, duration: 0)
        return view.contains(item, now: now, calendar: monday)
    }
}

/// A small generator with a fixed start, so the shuffle is the same in every run.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
