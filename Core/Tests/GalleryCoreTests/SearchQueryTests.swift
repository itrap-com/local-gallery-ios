import Foundation
import XCTest
@testable import GalleryCore

final class SearchQueryTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testEmptyTextIsEmptyQuery() {
        XCTAssertTrue(SearchQuery.parse("").isEmpty)
        XCTAssertTrue(SearchQuery.parse("  ,. ").isEmpty)
    }

    func testKindWordsAndPlurals() {
        XCTAssertEqual(SearchQuery.parse("Videos").kinds, [.video])
        XCTAssertEqual(SearchQuery.parse("selfie").kinds, [.selfie])
        XCTAssertEqual(SearchQuery.parse("favourites").kinds, [.favorite])
    }

    func testLivePhotosMeansLiveOnly() {
        XCTAssertEqual(SearchQuery.parse("live photos").kinds, [.live])
        XCTAssertEqual(SearchQuery.parse("screenshot pictures").kinds, [.screenshot])
    }

    func testYearMonthAndBoth() {
        XCTAssertEqual(SearchQuery.parse("2024").date, .year(2024))
        XCTAssertEqual(SearchQuery.parse("october").date, .month(10))
        XCTAssertEqual(SearchQuery.parse("Oct 2023").date, .monthOfYear(month: 10, year: 2023))
        XCTAssertEqual(SearchQuery.parse("2023 sept").date, .monthOfYear(month: 9, year: 2023))
    }

    func testNumbersThatAreNotYearsAreTerms() {
        let query = SearchQuery.parse("trip 42 12345")
        XCTAssertNil(query.date)
        XCTAssertEqual(query.terms, ["trip", "42", "12345"])
    }

    func testFillerWordsAreDroppedAndTheRestAreTerms() {
        let query = SearchQuery.parse("videos from the Beach trip in 2024")
        XCTAssertEqual(query.kinds, [.video])
        XCTAssertEqual(query.date, .year(2024))
        XCTAssertEqual(query.terms, ["beach", "trip"])
    }

    func testYearInterval() {
        let interval = DateMatch.year(2024).interval(in: utc)
        XCTAssertEqual(interval?.start, utc.date(from: DateComponents(year: 2024, month: 1, day: 1)))
        XCTAssertEqual(interval?.end, utc.date(from: DateComponents(year: 2025, month: 1, day: 1)))
    }

    func testMonthOfYearIntervalCrossesYearEnd() {
        let interval = DateMatch.monthOfYear(month: 12, year: 2023).interval(in: utc)
        XCTAssertEqual(interval?.start, utc.date(from: DateComponents(year: 2023, month: 12, day: 1)))
        XCTAssertEqual(interval?.end, utc.date(from: DateComponents(year: 2024, month: 1, day: 1)))
    }

    func testMonthOnlyHasNoIntervalButMatchesAnyYear() {
        XCTAssertNil(DateMatch.month(3).interval(in: utc))
        let march2019 = utc.date(from: DateComponents(year: 2019, month: 3, day: 15))!
        let april2019 = utc.date(from: DateComponents(year: 2019, month: 4, day: 15))!
        XCTAssertTrue(DateMatch.month(3).matches(march2019, in: utc))
        XCTAssertFalse(DateMatch.month(3).matches(april2019, in: utc))
    }

    func testShapesAndLengthsAreTheirOwnFilters() {
        let query = SearchQuery.parse("landscape short clips")
        XCTAssertEqual(query.shapes, [.landscape])
        XCTAssertEqual(query.lengths, [.short])
        XCTAssertEqual(query.kinds, [])
        XCTAssertEqual(query.terms, [])
        XCTAssertTrue(query.needsItemCheck)
    }

    func testAndroidsOneWordSpellingsWork() {
        XCTAssertEqual(SearchQuery.parse("shortclip"), SearchQuery.parse("shortclips"))
        XCTAssertEqual(SearchQuery.parse("longvideo").lengths, [.long])
        XCTAssertEqual(SearchQuery.parse("thisweek").date, .recent(.thisWeek))
    }

    func testSpansUpToNow() {
        XCTAssertEqual(SearchQuery.parse("today").date, .recent(.today))
        XCTAssertEqual(SearchQuery.parse("videos this month").date, .recent(.thisMonth))
        XCTAssertEqual(SearchQuery.parse("last 30 days").date, .recent(.last30Days))
        // A named month or year says more than a span does.
        XCTAssertEqual(SearchQuery.parse("today 2023").date, .year(2023))
    }

    func testSpansAreCheckedOnItemsToo() throws {
        let now = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 9, day: 2, hour: 12)))
        func item(day: Int) -> MediaFacts {
            MediaFacts(
                date: utc.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 8)),
                isVideo: false, width: 10, height: 10, duration: 0
            )
        }
        let query = SearchQuery.parse("squares today")
        XCTAssertTrue(query.accepts(item(day: 2), in: utc, now: now))
        XCTAssertFalse(query.accepts(item(day: 1), in: utc, now: now))
        XCTAssertFalse(query.accepts(item(day: 3), in: utc, now: now))
        XCTAssertEqual(
            query.date?.interval(in: utc, now: now),
            RecentSpan.today.interval(now: now, calendar: utc)
        )
    }

    /// Month names and years from 1900 to 2100 are Gregorian, whatever calendar the iPhone shows.
    func testTypedDatesMeanTheSameInEveryCalendar() throws {
        let may2019 = try XCTUnwrap(utc.date(from: DateComponents(year: 2019, month: 5, day: 20)))
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = utc.timeZone
            for typed in ["2019", "may", "may 2019"] {
                let match = try XCTUnwrap(SearchQuery.parse(typed).date)
                XCTAssertEqual(match.interval(in: calendar), match.interval(in: utc), "\(typed), \(identifier)")
                XCTAssertTrue(match.matches(may2019, in: calendar), "\(typed), \(identifier)")
            }
        }
    }

    func testSpokenFormsOfVideoKinds() {
        XCTAssertEqual(SearchQuery.parse("slo-mo").kinds, [.slowMotion])
        XCTAssertEqual(SearchQuery.parse("slow motion videos").kinds, [.slowMotion])
        XCTAssertEqual(SearchQuery.parse("time lapse").kinds, [.timeLapse])
        XCTAssertEqual(SearchQuery.parse("raw photos").kinds, [.raw])
        XCTAssertEqual(SearchQuery.parse("gifs").kinds, [.animated])
    }

    func testAlbumNamesMadeOfKnownWordsStayFindable() {
        XCTAssertEqual(SearchQuery.parse("Times Square").phrase, "times square")
        XCTAssertNil(SearchQuery.parse("squares").phrase, "one known word is a filter, not a name")
        XCTAssertNil(SearchQuery.parse("beach trip").phrase, "plain words already match names")
    }

    func testPunctuationInNamesDoesNotMatter() {
        func finds(_ typed: String, _ name: String) -> Bool {
            let query = SearchQuery.parse(typed)
            return SearchQuery.name(name, contains: query.phrase.map { [$0] } ?? query.terms)
        }
        XCTAssertTrue(finds("mum & dad 2024", "Mum & Dad 2024"))
        XCTAssertTrue(finds("mum dad 2024", "Mum & Dad (2024)"))
        XCTAssertTrue(finds("mum's 60th", "Mum’s 60th"), "the iPhone's keyboard types a curly apostrophe")
        XCTAssertTrue(finds("mums 60th", "Mum's 60th"))
        XCTAssertTrue(finds("summ", "Summer"), "a name is found while it is being typed")
        XCTAssertTrue(finds("trip beach", "Beach trip"), "plain words match in any order")
        XCTAssertFalse(finds("beach trip", "Beach day"), "every word has to be there")
        XCTAssertFalse(finds("beach 2023", "Beach 2024"))
    }

    func testAcceptsNarrowsByShapeLengthAndMonth() {
        func item(_ width: Int, _ height: Int, video: Bool = false, seconds: Double = 0, month: Int = 3) -> MediaFacts {
            MediaFacts(
                date: utc.date(from: DateComponents(year: 2021, month: month, day: 5)),
                isVideo: video, width: width, height: height, duration: seconds
            )
        }
        XCTAssertEqual(SearchQuery.parse("vertical videos").shapes, [.portrait])
        XCTAssertEqual(SearchQuery.parse("horizontal").shapes, [.landscape])
        let squares = SearchQuery.parse("squares")
        XCTAssertTrue(squares.accepts(item(1000, 1000), in: utc))
        XCTAssertFalse(squares.accepts(item(1600, 900), in: utc))
        XCTAssertFalse(squares.accepts(item(0, 0), in: utc), "an unknown size is never guessed")
        let clips = SearchQuery.parse("landscape short clips march")
        XCTAssertTrue(clips.accepts(item(1920, 1080, video: true, seconds: 12), in: utc))
        XCTAssertFalse(clips.accepts(item(1920, 1080, video: true, seconds: 45), in: utc))
        XCTAssertFalse(clips.accepts(item(1920, 1080), in: utc), "a photo has no length")
        XCTAssertFalse(clips.accepts(item(1920, 1080, video: true, seconds: 12, month: 4), in: utc))
        XCTAssertFalse(SearchQuery.parse("videos 2024").needsItemCheck)
        XCTAssertTrue(SearchQuery.parse("march").needsItemCheck)
        XCTAssertTrue(SearchQuery.parse("squares").needsItemCheck)
        XCTAssertTrue(SearchQuery.parse("long videos").needsItemCheck)
    }
}
