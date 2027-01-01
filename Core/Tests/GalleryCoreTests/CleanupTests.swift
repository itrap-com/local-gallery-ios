import Foundation
import XCTest
@testable import GalleryCore

/// Grouping, keeping, marking and the last check before deleting. The Android app's
/// DuplicateGroupingTest, PerceptualClusteringTest and DedupSelectionTest cover the same ground.
final class CleanupTests: XCTestCase {
    // MARK: Which copy stays

    func testTheOldestCopyStays() {
        let groups = identical([item("c", date: 30), item("a", date: 10), item("b", date: 20)])
        XCTAssertEqual(groups.map(\.keptID), ["a"])
        XCTAssertEqual(groups[0].others.map(\.id), ["b", "c"])
        XCTAssertEqual(groups[0].kept?.id, "a")
    }

    func testUnknownDatesSortLastAndTiesUseTheIdentifier() {
        XCTAssertEqual(identical([item("a"), item("z", date: 5)])[0].keptID, "z")
        XCTAssertEqual(identical([item("y"), item("x")])[0].keptID, "x")
        XCTAssertEqual(identical([item("z", date: 5), item("a", date: 5)])[0].keptID, "a")
    }

    /// The copy that stays takes over albums and favorites, so quality decides first between copies of
    /// one picture. A messenger's small copy sits in an album of its own and must not win by that.
    func testTheBestVersionOfOnePictureStays() {
        let copies = [
            item("older", date: 1_000, pixels: 12), item("old", date: 2_001, pixels: 12),
            item("album", date: 2_002, pixels: 12, worth: .inAlbum),
            item("favorite", date: 2_003, pixels: 12, worth: .favorite),
            item("place", date: 3_000, pixels: 12, worth: .location),
            item("live", date: 4_000, pixels: 12, worth: .motion), item("full", date: 5_000, pixels: 48),
            item("small", date: 0, pixels: 2, worth: [.favorite, .inAlbum, .motion, .location]),
        ]
        XCTAssertEqual(
            identical(copies)[0].copies.map(\.id),
            ["full", "live", "place", "older", "favorite", "album", "old", "small"]
        )
    }

    /// With as many pixels, the smaller file was usually compressed harder. Sizes are read last, so the
    /// choice is made again then.
    func testTheLargerFileStaysAmongEqualOnes() {
        let groups = saved([item("a", date: 5, pixels: 12, bytes: nil), item("b", date: 5, pixels: 12, bytes: nil)])
            + saved([item("c", date: 5, pixels: 12, bytes: nil), item("d", date: 1, pixels: 12, bytes: nil)])
        XCTAssertEqual(groups.map(\.keptID), ["a", "d"])
        let measured = CopyGrouping.measured(groups, sizes: ["a": 10, "b": 20, "c": 500])
        XCTAssertEqual(measured.map(\.keptID), ["b", "c"])
        XCTAssertEqual(measured.map(\.id), ["b", "c"])
        XCTAssertEqual(measured.map { $0.copies.map(\.byteCount) }, [[20, 10], [500, nil]])
    }

    /// Different photos can't take over each other's worth, so the owner's own choice comes first.
    func testTheFavoriteStaysAmongSimilarPhotos() {
        let photos = [
            item("old", date: 1, pixels: 12), item("album", date: 2, pixels: 12, worth: .inAlbum),
            item("live", date: 3, pixels: 12, worth: .motion), item("full", date: 4, pixels: 24),
            item("favorite", date: 5, pixels: 2, worth: .favorite), item("place", date: 6, pixels: 12, worth: .location),
        ]
        XCTAssertEqual(
            similar(photos.map { ($0, 0) })[0].copies.map(\.id),
            ["favorite", "full", "live", "album", "place", "old"]
        )
    }

    // MARK: Likely copies

    func testOnlyPicturesThatAgreeAlmostPerfectlyMayBeCopies() {
        XCTAssertEqual(CopyGrouping.likelyCopies([look(0), look(100), look(10), look(111)]), [[0, 2]])
        XCTAssertEqual(CopyGrouping.likelyCopies([]), [])
    }

    func testAClusterReachesOverPicturesInBetween() {
        XCTAssertEqual(CopyGrouping.likelyCopies([look(0), look(20), look(10)]).map { $0.map { $0.sorted() } }, [[0, 1, 2]])
    }

    func testPlainPicturesAreNoLikelyCopies() {
        let plain = PictureLook(brighter: .zero, darker: .zero, red: 9, green: 9, blue: 9)
        XCTAssertTrue(plain.isPlain)
        XCTAssertFalse(look(0).isPlain)
        XCTAssertEqual(CopyGrouping.likelyCopies([plain, plain]), [])
    }

    func testLikelyCopiesHaveTheSameColorAndShape() {
        func tinted(_ red: UInt8) -> PictureLook { PictureLook(brighter: .init(9, 9, 9, 9), darker: .zero, red: red) }
        XCTAssertEqual(CopyGrouping.likelyCopies([tinted(0), tinted(8)]), [[0, 1]])
        XCTAssertEqual(CopyGrouping.likelyCopies([tinted(0), tinted(9)]), [])
        XCTAssertEqual(CopyGrouping.likelyCopies([tinted(255), tinted(247)]), [[0, 1]])
        func shaped(_ aspect: Double, green: UInt8 = 0) -> PictureLook {
            PictureLook(brighter: .init(9, 9, 9, 9), darker: .zero, green: green, aspect: aspect)
        }
        XCTAssertEqual(CopyGrouping.likelyCopies([shaped(1), shaped(1, green: 8)]), [[0, 1]])
        XCTAssertEqual(CopyGrouping.likelyCopies([shaped(1), shaped(1, green: 9)]), [])
        XCTAssertEqual(CopyGrouping.likelyCopies([shaped(1), shaped(1.03)]), [[0, 1]])
        XCTAssertEqual(CopyGrouping.likelyCopies([shaped(1), shaped(1.04)]), [])
    }

    func testCancellingStopsTheSearchForCopies() {
        var questions = 0
        XCTAssertNil(CopyGrouping.likelyCopies([look(0), look(60), look(120)]) {
            questions += 1
            return questions == 2
        })
        XCTAssertEqual(questions, 2)
    }

    // MARK: Groups of copies

    func testTheSameFilesAreCopies() throws {
        let groups = try copies([
            LikelyCopy(item: item("a", content: "x")), LikelyCopy(item: item("b", content: "y")),
            LikelyCopy(item: item("c", content: "x")), LikelyCopy(item: item("d")), LikelyCopy(item: item("e")),
        ])
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["a", "c"]], "and files that weren't read are unknown, not equal")
    }

    func testTheSamePictureInAnotherFileIsACopy() throws {
        let groups = try copies([
            LikelyCopy(item: item("small", pixels: 2, content: "y"), detail: try picture(changedBy: 5)),
            LikelyCopy(item: item("full", pixels: 12, content: "x"), detail: try picture()),
            LikelyCopy(item: item("other", pixels: 12, content: "z"), detail: try picture(changedBy: 60)),
        ])
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["full", "small"]])
    }

    /// A copy with fewer than 300,000 pixels can't fill the closer look sharply, so it is compared in larger
    /// cells. One with as many pixels as a 640 x 480 photo is compared at the full size.
    func testASmallCopyIsComparedInLargerCells() throws {
        func isCopy(pixels: Int) throws -> Bool {
            LikelyCopy(item: item("full", pixels: 12_000_000), detail: try picture())
                .isCopy(of: LikelyCopy(item: item("small", pixels: pixels), detail: try checkered()))
        }
        XCTAssertTrue(try isCopy(pixels: 299_999))
        XCTAssertFalse(try isCopy(pixels: 300_000))
        XCTAssertFalse(try isCopy(pixels: 0), "nobody knows how many pixels it has")
    }

    /// B is within the limit of both others, but they are too far from each other. Whichever the owner
    /// keeps, every other member of its group has to be a copy of it.
    func testEveryMemberIsACopyOfEveryOther() throws {
        let groups = try copies([
            LikelyCopy(item: item("a", pixels: 3), detail: try picture()),
            LikelyCopy(item: item("b", pixels: 2), detail: try picture(changedBy: 7)),
            LikelyCopy(item: item("c", pixels: 1), detail: try picture(changedBy: 14)),
        ])
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["a", "b"]])
    }

    /// Thousands of shots of one view take a while to tell apart.
    func testCancellingStopsTheCloserLook() throws {
        let shots = try (0..<4).map { LikelyCopy(item: item("\($0)"), detail: try picture(changedBy: UInt8($0 * 20))) }
        var questions = 0
        XCTAssertNil(CopyGrouping.duplicates(shots) {
            questions += 1
            return questions == 3
        })
        XCTAssertEqual(questions, 3)
    }

    /// Only a video's first frame is compared, and a fixed camera makes many that start and last the same.
    func testAVideoInAnotherFileNeedsAnotherSizeAndTheSameLength() throws {
        func isCopy(pixels: Int, duration: Double, isVideo: Bool = true, content: String? = nil) throws -> Bool {
            let full = LikelyCopy(
                item: item("full", isVideo: true, pixels: 12, content: "x"), detail: try picture(), duration: 10
            )
            return full.isCopy(of: LikelyCopy(
                item: item("other", isVideo: isVideo, pixels: pixels, content: content),
                detail: try picture(), duration: duration
            ))
        }
        XCTAssertTrue(try isCopy(pixels: 2, duration: 10.2))
        XCTAssertFalse(try isCopy(pixels: 2, duration: 10.5))
        XCTAssertFalse(try isCopy(pixels: 12, duration: 10))
        XCTAssertTrue(try isCopy(pixels: 12, duration: 10, content: "x"))
        XCTAssertFalse(try isCopy(pixels: 0, duration: 10), "nobody knows whether its size is another one")
        XCTAssertFalse(try isCopy(pixels: 2, duration: 10, isVideo: false), "a photo of the first frame")
    }

    /// With frames from its middle, a video of the same size in another file can be a copy, and one that
    /// only starts the same isn't.
    func testAVideosMiddleDecidesWhenItWasRead() throws {
        let same = [try picture(), try checkered(), try picture(changedBy: 40)]
        func isCopy(pixels: Int, frames: [PictureDetail], theirs: [PictureDetail]? = nil, duration: Double = 10) throws -> Bool {
            let full = LikelyCopy(
                item: item("full", isVideo: true, pixels: 12, content: "x"), detail: try picture(), duration: 10, frames: theirs ?? same
            )
            return full.isCopy(of: LikelyCopy(
                item: item("other", isVideo: true, pixels: pixels), detail: try picture(), duration: duration, frames: frames
            ))
        }
        XCTAssertTrue(try isCopy(pixels: 12, frames: same), "exported again")
        XCTAssertTrue(try isCopy(pixels: 2, frames: same))
        let otherMiddle = [try picture(), try picture(changedBy: 40), try picture(changedBy: 40)]
        XCTAssertFalse(try isCopy(pixels: 2, frames: otherMiddle), "only the start is the same")
        XCTAssertFalse(try isCopy(pixels: 12, frames: same, duration: 10.5))
        XCTAssertFalse(try isCopy(pixels: 12, frames: Array(same.prefix(2))), "a frame is missing, so the size has to differ")
        XCTAssertFalse(try isCopy(pixels: 12, frames: same, theirs: []))
        XCTAssertTrue(try isCopy(pixels: 2, frames: [], theirs: []), "neither was read: as before")
    }

    /// A video under 50,000 pixels, such as 176 x 144, is compared in rough cells, so its bled edges don't
    /// hide it. A photo that small, or a larger video, is still compared as before.
    func testATinyVideoIsComparedInRoughCells() throws {
        let frames = [try picture(), try checkered(), try picture(changedBy: 40)]
        func isCopy(pixels: Int, isVideo: Bool = true, middle: [PictureDetail]? = nil) throws -> Bool {
            let full = LikelyCopy(
                item: item("full", isVideo: isVideo, pixels: 1_000_000), detail: try picture(), duration: 10, frames: isVideo ? frames : []
            )
            return full.isCopy(of: LikelyCopy(
                item: item("tiny", isVideo: isVideo, pixels: pixels), detail: try bled(try picture()), duration: 10,
                frames: isVideo ? try (middle ?? frames).map(bled) : []
            ))
        }
        XCTAssertTrue(try isCopy(pixels: 176 * 144))
        XCTAssertFalse(try isCopy(pixels: 320 * 180), "compared in coarse cells")
        XCTAssertFalse(try isCopy(pixels: 176 * 144, isVideo: false), "a photo")
        XCTAssertFalse(try isCopy(pixels: 176 * 144, middle: [try picture(), try picture(changedBy: 40), try picture(changedBy: 40)]),
                       "only the start is the same")
    }

    /// A dark frame between scenes shows nothing clear, so it has to be the same dark frame.
    func testAPlainFrameHasToBeTheSamePlainFrame() throws {
        func plain(_ value: UInt8) throws -> PictureDetail {
            try XCTUnwrap(PictureDetail(drawing: Array((0..<(PictureDetail.sampleSide * PictureDetail.sampleSide)).map { _ in [value, value, value, 255] }.joined())))
        }
        XCTAssertTrue(try plain(10).showsSameFrame(as: plain(12)))
        XCTAssertFalse(try plain(10).showsSameFrame(as: plain(60)))
        XCTAssertFalse(try plain(10).showsSameFrame(as: picture()))
        XCTAssertTrue(try picture().showsSameFrame(as: picture(changedBy: 4)))
        XCTAssertFalse(try picture().showsSameFrame(as: picture(changedBy: 40)))
    }

    func testFramesOfCopiesAreReadAtTheSameTimes() {
        let times = LikelyCopy.frameTimes(durations: [10.2, 10, 30, 10.1])
        XCTAssertEqual(times[0], [2.5, 5, 7.5])
        XCTAssertEqual(times[1], [2.5, 5, 7.5])
        XCTAssertEqual(times[3], [2.5, 5, 7.5])
        XCTAssertEqual(times[2], [7.5, 15, 22.5])
        XCTAssertEqual(LikelyCopy.frameTimes(durations: []), [])
    }

    /// Two clips that start alike are similar only when their middles are similar too.
    func testSimilarVideosNeedSimilarMiddles() {
        let videos = [item("a", isVideo: true, date: 1), item("b", isVideo: true, date: 2), item("c", isVideo: true, date: 3)]
        let starts = videos.map { (item: $0, look: look(0)) }
        XCTAssertEqual(CopyGrouping.similar(starts)?.first?.copies.count, 3)
        let grouped = CopyGrouping.similar(starts, middles: [look(0), look(5), look(80)])
        XCTAssertEqual(grouped?.map { $0.copies.map(\.id) }, [["a", "b"]])
    }

    /// A clip saved again with its end cut off starts like the video and is shorter. Each such pair is read
    /// at the shorter one's quarter, half and three quarters.
    func testPossibleTrimsPairAShorterVideoWithEachLongerOne() {
        let trims = CopyGrouping.possibleTrims([[0, 1, 2]], durations: [8, 6, 8.1], together: [[0, 2]])
        XCTAssertEqual(trims, [
            PossibleTrim(shorter: 1, longer: 0, times: [1.5, 3, 4.5]),
            PossibleTrim(shorter: 1, longer: 2, times: [1.5, 3, 4.5]),
        ])
        XCTAssertEqual(CopyGrouping.possibleTrims([[0, 1]], durations: [8, 7.9], together: []), [],
                       "A few frames apart is a copy in its length, which the middles decide.")
        XCTAssertEqual(CopyGrouping.possibleTrims([[0, 1]], durations: [8, 6], together: [[1, 0]]), [],
                       "Videos in one group already need no frames.")
        XCTAssertEqual(CopyGrouping.possibleTrims([[0, 1]], durations: [8, 0], together: []), [])
        let many = Array(0...CopyGrouping.maxTrimmedCluster)
        XCTAssertEqual(CopyGrouping.possibleTrims([many], durations: many.map(Double.init), together: []), [],
                       "Too many clips that start alike would take too long.")
    }

    /// All three frames have to be alike. A clip that starts like another and then goes on with something else
    /// is still alike in the middle.
    func testATrimNeedsAllThreeFramesAlike() {
        let frames = [look(0), look(0), look(0)]
        XCTAssertTrue(CopyGrouping.isTrim(shorter: frames, longer: frames))
        XCTAssertFalse(CopyGrouping.isTrim(shorter: frames, longer: [look(0), look(0), look(80)]))
        XCTAssertFalse(CopyGrouping.isTrim(shorter: [look(0), look(0)], longer: [look(0), look(0)]))
    }

    /// A video with its end cut off joins the video, although their middles differ.
    func testATrimmedVideoIsSimilarToTheVideo() {
        // Saved hours apart, so the middles need 90 %.
        let videos = [item("whole", isVideo: true, date: 0), item("cut", isVideo: true, date: 10_000),
                      item("other", isVideo: true, date: 20_000)]
        let starts = videos.map { (item: $0, look: look(0)) }
        let middles = [look(0), look(40), look(80)]
        XCTAssertEqual(CopyGrouping.similar(starts, middles: middles)?.count, 0)
        let grouped = CopyGrouping.similar(
            starts, trims: [PossibleTrim(shorter: 1, longer: 0, times: [1, 2, 3])], middles: middles
        )
        XCTAssertEqual(grouped?.map { $0.copies.map(\.id) }, [["whole", "cut"]])
        XCTAssertEqual(grouped?.first?.edits, ["cut": .same])
    }

    func testGroupsThatFreeTheMostComeFirst() {
        let groups = CopyGrouping.measured(identical([
            item("small1", date: 1), item("small2", date: 2),
        ]) + identical([
            item("big1", date: 1), item("big2", date: 2), item("big3", date: 3),
        ]), sizes: ["small1": 50, "small2": 50, "big1": 100, "big2": 100, "big3": 100])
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
        XCTAssertTrue(look(0).isSimilar(to: look(25), secondsApart: 1))
        XCTAssertTrue(look(25).isSimilar(to: look(50), secondsApart: 1))
        XCTAssertFalse(look(0).isSimilar(to: look(50), secondsApart: 2))
        let groups = similar([(item("a", date: 1), 0), (item("b", date: 2), 25), (item("c", date: 3), 50)])
        XCTAssertEqual(groups.map { $0.copies.map(\.id) }, [["a", "b"]])
        // The same when the one that stays isn't the one with the most pixels.
        let loved = similar([
            (item("a", date: 1, pixels: 2, worth: .favorite), 0), (item("b", date: 2, pixels: 12), 25),
            (item("c", date: 3, pixels: 12), 50),
        ])
        XCTAssertEqual(loved.map { $0.copies.map(\.id) }, [["a", "b"]])
    }

    /// The search looks up photos by color first, and must not miss one at the limit.
    func testSimilarPhotosMayDifferInColor() {
        func groups(_ red: UInt8) -> Int {
            let looks = [0, red].map { PictureLook(brighter: .init(9, 9, 9, 9), darker: .zero, red: $0) }
            return CopyGrouping.similar([(item: item("a"), look: looks[0]), (item: item("b"), look: looks[1])])?.count ?? -1
        }
        XCTAssertEqual(groups(48), 1)
        XCTAssertEqual(groups(49), 0)
    }

    /// Two photos of a horizon look alike whenever they were taken. Two tries at one shot are taken
    /// within minutes.
    func testPhotosTakenMinutesApartNeedToAgreeLess() {
        func groups(_ first: Double?, _ second: Double?, lookApart: Int) -> Int {
            similar([(item("a", date: first), 0), (item("b", date: second), lookApart)]).count
        }
        XCTAssertEqual(groups(1_000, 1_300, lookApart: 40), 1)
        XCTAssertEqual(groups(1_300, 1_000, lookApart: 40), 1)
        XCTAssertEqual(groups(1_000, 1_301, lookApart: 40), 0)
        for (date, count) in [(1_300.0, 1), (1_301, 0)] {
            let before = similar([(item("later", date: date, worth: .favorite), 0), (item("earlier", date: 1_000), 40)])
            XCTAssertEqual(before.count, count, "looking back from the one that stays")
        }
        XCTAssertEqual(groups(nil, nil, lookApart: 40), 0, "two unknown dates aren't the same date")
        XCTAssertEqual(groups(1_000, 9_999_999, lookApart: 10), 1, "the same picture, edited or saved again")
        XCTAssertEqual(groups(nil, nil, lookApart: 10), 1)
    }

    func testASeriesIsFoundWhereverItIsInTheLibrary() {
        let others = (0..<50).map { (item("x\($0)", date: Double($0) * 10_000), ($0 % 2 == 0) ? 60 : 120) }
        let series = [1.0, 2, 3].map { (item("s\(Int($0))", date: 250_000 + $0), 0) }
        XCTAssertEqual(similar(others.filter { $0.0.date != 250_000 } + series).first { $0.id == "s1" }?.copies.map(\.id), ["s1", "s2", "s3"])
    }

    func testAnItemJoinsOnlyOneGroup() {
        let items = (0..<40).map { (item("i\($0)", date: Double($0)), $0 % 4 * 14) }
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
        let equal = similar([
            (item("q1", date: 1), 0), (item("q2", date: 2), 0), (item("p1", date: 1), 100), (item("p2", date: 2), 100),
        ])
        XCTAssertEqual(equal.map(\.id), ["p1", "q1"], "always in the same order")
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
        XCTAssertEqual(CleanupReview(groups: threeCopies(), kind: .duplicates).marked, ["b", "c"])
        XCTAssertEqual(CleanupReview(groups: threeCopies()).marked, [])
    }

    /// Only a copy that has nothing the kept one lacks is suggested for deletion.
    func testASmallerCopyStartsMarkedAndAnEqualOneDoesNot() {
        let groups = saved([
            item("full", date: 1, pixels: 12, worth: .location, content: "x"), item("again", date: 9, pixels: 12, content: "x"),
            item("small", date: 9, pixels: 2, content: "y"), item("unread", date: 9, pixels: 2),
            item("loved", date: 9, pixels: 2, worth: [.location, .inAlbum, .favorite], content: "z"),
            item("resaved", date: 9, pixels: 12, content: "w"),
        ])
        XCTAssertEqual(groups[0].keptID, "full")
        XCTAssertEqual(CleanupReview(groups: groups, kind: .duplicates).marked, ["again", "small", "unread", "loved"])
    }

    func testACopyWithALocationOfItsOwnIsNotSuggested() {
        func suggested(_ content: String, keptHas: CopyWorth = []) -> Set<String> {
            CleanupReview(groups: saved([
                item("full", date: 1, pixels: 12, worth: keptHas, content: "x"),
                item("other", date: 2, pixels: content == "x" ? 12 : 2, worth: .location, content: content),
            ]), kind: .duplicates).marked
        }
        XCTAssertEqual(suggested("y"), [])
        XCTAssertEqual(suggested("y", keptHas: .location), ["other"])
        // Photos can add a place without touching the files. The copy that has it ranks higher.
        XCTAssertEqual(suggested("x"), ["full"])
    }

    /// Only a still was compared, so the rest may go on differently.
    func testASmallerCopyThatMovesIsNotSuggested() {
        func suggested(isVideo: Bool, worth: CopyWorth) -> Set<String> {
            CleanupReview(groups: saved([
                item("full", isVideo: isVideo, date: 2, pixels: 12, worth: worth, content: "x"),
                item("small", isVideo: isVideo, date: 3, pixels: 2, worth: worth, content: "y"),
                item("again", isVideo: isVideo, date: 1, pixels: 12, worth: worth, content: "x"),
            ]), kind: .duplicates).marked
        }
        XCTAssertEqual(suggested(isVideo: true, worth: []), ["full"])
        XCTAssertEqual(suggested(isVideo: false, worth: .motion), ["full"])
        XCTAssertEqual(suggested(isVideo: false, worth: []), ["full", "small"])
    }

    /// The one that stays may have edits of its own, but not these.
    func testASmallerCopyThatIsMoreThanItsPixelsIsNotSuggested() {
        func suggested(_ worth: CopyWorth, content: String? = nil) -> Set<String> {
            CleanupReview(groups: saved([
                item("full", date: 1, pixels: 12, worth: worth, content: "x"),
                item("other", date: 2, pixels: content == "x" ? 12 : 2, worth: worth, content: content),
            ]), kind: .duplicates).marked
        }
        for worth in [CopyWorth.edits, .depth, .raw] {
            XCTAssertEqual(suggested(worth), [])
            XCTAssertEqual(suggested(worth, content: "x"), ["other"], "an identical one has the same")
        }
        XCTAssertEqual(suggested([.favorite, .inAlbum]), ["other"], "the copy that stays takes these over")
    }

    func testACopyOfUnknownSizeIsNotSuggested() {
        let groups = saved([item("full", pixels: 12), item("unknown", pixels: 0), item("small", pixels: 2)])
        XCTAssertEqual(groups[0].keptID, "full")
        XCTAssertEqual(CleanupReview(groups: groups, kind: .duplicates).marked, ["small"])
    }

    /// An enlarged version has more pixels than the photo it was made from.
    func testASmallerCopyThatIsOlderIsNotSuggested() {
        func suggested(_ full: Double?, _ small: Double?) -> Bool {
            !CleanupReview(groups: saved([
                item("full", date: full, pixels: 48), item("small", date: small, pixels: 12),
            ]), kind: .duplicates).marked.isEmpty
        }
        XCTAssertFalse(suggested(1_000, 939))
        XCTAssertTrue(suggested(1_000, 940), "the same second, written down less precisely")
        XCTAssertTrue(suggested(1_000, 2_000))
        XCTAssertFalse(suggested(nil, 1_000), "the date would be lost")
        XCTAssertTrue(suggested(1_000, nil))
        XCTAssertTrue(suggested(nil, nil))
    }

    /// Photos can change a date without touching the file, so identical copies may have different ones.
    func testAnIdenticalCopyThatIsOlderIsNotSuggested() {
        func suggested(_ date: Double?) -> Set<String> {
            CleanupReview(groups: saved([
                item("place", date: date, pixels: 12, worth: .location, content: "x"),
                item("plain", date: 1_000, pixels: 12, content: "x"),
            ]), kind: .duplicates).marked
        }
        XCTAssertEqual(suggested(1_030), ["plain"])
        XCTAssertEqual(suggested(500), ["plain"])
        XCTAssertEqual(suggested(2_000), [])
        XCTAssertEqual(suggested(nil), [])
    }

    func testCopiesSayHowTheyCompareWithTheOneThatStays() {
        let kept = item("kept", pixels: 12, content: "x")
        XCTAssertEqual(item("a", pixels: 12, content: "x").relation(to: kept), .identical)
        XCTAssertEqual(item("a", pixels: 12, content: "y").relation(to: kept), .sameSize)
        XCTAssertEqual(item("a", pixels: 12).relation(to: item("b", pixels: 12)), .sameSize, "unread files aren't identical")
        XCTAssertEqual(item("a", pixels: 2).relation(to: kept), .smaller)
        XCTAssertEqual(item("a", pixels: 48).relation(to: kept), .larger)
        XCTAssertEqual(item("a", pixels: 0).relation(to: kept), .sameSize, "unknown isn't small")
        XCTAssertEqual(kept.relation(to: item("a", pixels: 0)), .sameSize)
    }

    func testKeepingAnotherCopySwapsTheTwo() {
        var review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        review.keep("b", in: "a")
        XCTAssertEqual(review.groups[0].keptID, "b")
        XCTAssertEqual(review.marked, ["a", "c"])
        XCTAssertEqual(review.groups[0].id, "a", "the group keeps its identity")
    }

    /// The marks were there because the full-size copy would stay.
    func testKeepingASmallerCopyClearsTheMarksOfBetterOnes() {
        var review = CleanupReview(
            groups: saved([item("full", pixels: 12), item("middle", pixels: 8), item("small", pixels: 2), item("tiny", pixels: 1)]),
            kind: .duplicates
        )
        XCTAssertEqual(review.marked, ["middle", "small", "tiny"])
        review.keep("small", in: "full")
        XCTAssertEqual(review.marked, ["tiny"])
        review.keep("full", in: "full")
        XCTAssertEqual(review.marked, ["tiny"], "a copy the owner chose to keep isn't suggested again")
        review.markSuggested()
        XCTAssertEqual(review.marked, ["middle", "small", "tiny"])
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
        review.setOthersMarked(true, in: "a")
        review.keep("b", in: "a")
        XCTAssertEqual(review.marked, ["c"], "only what the owner selected stays selected")
    }

    func testKeepingASkippedCopyMarksNothingNew() {
        var review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        review.toggle("c", in: "a")
        review.keep("c", in: "a")
        XCTAssertEqual(review.marked, ["b"])
        // The owner skipped c, and that stays so when b is kept.
        review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        review.toggle("c", in: "a")
        review.keep("b", in: "a")
        XCTAssertEqual(review.marked, ["a"])
    }

    /// Keep All on a and b. Then c arrives, and the scan shows all three.
    func testACopyTheOwnerKeptBeforeIsNotSuggested() {
        func review(sparing spared: Set<String>) -> CleanupReview {
            CleanupReview(groups: threeCopies(), kind: .duplicates, sparing: spared)
        }
        var later = review(sparing: ["a", "b"])
        XCTAssertEqual(later.marked, ["c"])
        later.clearMarks()
        later.markSuggested()
        XCTAssertEqual(later.marked, ["c"])
        later.keep("c", in: "a")
        XCTAssertEqual(later.marked, [], "nor does it take over a mark")
        later.toggle("b", in: "a")
        XCTAssertEqual(later.marked, ["b"], "the owner may change their mind")
        XCTAssertEqual(review(sparing: ["elsewhere"]).marked, ["b", "c"])
    }

    func testTheKeptCopyCannotBeMarked() {
        var review = CleanupReview(groups: threeCopies())
        review.toggle("a", in: "a")
        review.toggle("stranger", in: "a")
        review.toggle("b", in: "no such group")
        review.keep("stranger", in: "a")
        XCTAssertEqual(review, CleanupReview(groups: threeCopies()))
        review.setOthersMarked(true, in: "a")
        XCTAssertEqual(review.state(of: "a", in: review.groups[0]), .kept)
        XCTAssertFalse(review.marked.contains("a"))
    }

    func testMarkingOneGroupLeavesTheOthers() {
        var review = CleanupReview(groups: twoGroups())
        review.setOthersMarked(true, in: "x")
        XCTAssertEqual(review.marked, ["y"])
        review.setOthersMarked(true, in: "a")
        XCTAssertEqual(review.marked, ["b", "c", "y"])
        review.setOthersMarked(false, in: "a")
        XCTAssertEqual(review.marked, ["y"])
        review.clearMarks()
        XCTAssertEqual(review.marked, [])
    }

    func testTheSuggestionsComeBackOnRequest() {
        var review = CleanupReview(groups: twoGroups(), kind: .duplicates)
        review.clearMarks()
        review.markSuggested()
        XCTAssertEqual(review.marked, ["b", "c", "y"])
        review = CleanupReview(groups: twoGroups())
        review.markSuggested()
        XCTAssertEqual(review.marked, [], "similar photos are never suggested for deletion")
    }

    func testKeepingAllTakesAGroupOutAndPutsItBackAsItWas() throws {
        var review = CleanupReview(groups: twoGroups(), kind: .duplicates)
        review.toggle("c", in: "a")
        let before = review
        let dismissal = try XCTUnwrap(review.dismiss("a"))
        XCTAssertEqual(dismissal.ids, ["a", "b", "c"])
        XCTAssertEqual(review.groups.map(\.id), ["x"])
        XCTAssertEqual(review.marked, ["y"])
        XCTAssertNil(review.dismiss("a"))
        review.restore(dismissal)
        XCTAssertEqual(review, before)
        review.restore(dismissal)
        XCTAssertEqual(review, before, "a group is never there twice")
        // The second of two goes back behind the first, or to the top when the first is gone.
        let second = try XCTUnwrap(review.dismiss("x"))
        review.restore(second)
        XCTAssertEqual(review, before)
        _ = review.dismiss("x")
        _ = review.dismiss("a")
        review.restore(second)
        XCTAssertEqual(review.groups.map(\.id), ["x"])
    }

    func testTotalsCountOnlyMarkedCopiesAndAdmitUnknownSizes() {
        var review = CleanupReview(groups: identical([
            item("a", date: 1, bytes: 100), item("b", date: 2, bytes: 30), item("c", date: 3, bytes: nil),
        ]), kind: .duplicates)
        XCTAssertEqual(review.markedCount(), 2)
        XCTAssertEqual(review.markedSize(), SizeTotal(bytes: 30, isComplete: false))
        review.toggle("c", in: "a")
        XCTAssertEqual(review.markedSize(in: "a"), SizeTotal(bytes: 30, isComplete: true))
        XCTAssertEqual(review.markedSize(in: "other"), SizeTotal())
    }

    // MARK: When the library changes

    func testForgettingTheKeptCopyKeepsTheNextBestAndClearsTheGroup() {
        var review = CleanupReview(groups: twoGroups(), kind: .duplicates)
        review.forget(["a"])
        XCTAssertEqual(review.groups.map(\.keptID), ["b", "x"])
        XCTAssertEqual(review.marked, ["y"], "the other group isn't touched")
    }

    func testForgettingAnotherCopyKeepsTheSelection() {
        var review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        review.forget(["b"])
        XCTAssertEqual(review.groups[0].keptID, "a")
        XCTAssertEqual(review.marked, ["c"])
    }

    /// B and C both look like A, but not like each other. The owner marks C because A stays. When A is
    /// gone, C must not be deleted in favour of B, however often the owner taps Delete.
    func testAPhotoIsNotDeletedForOneItDoesNotResemble() {
        XCTAssertFalse(look(0).isSimilar(to: look(60), secondsApart: 1))
        var review = CleanupReview(groups: similar([
            (item("A", date: 1), 30), (item("B", date: 2), 0), (item("C", date: 3), 60),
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
        var review = CleanupReview(groups: twoGroups(), kind: .duplicates)
        review.forget(["b", "c"])
        XCTAssertEqual(review.groups.map(\.id), ["x"])
        XCTAssertEqual(review.marked, ["y"])
        review.forget(["x"])
        XCTAssertEqual(review.groups, [])
        XCTAssertEqual(review.marked, [])
    }

    // MARK: The plan

    func testThePlanNamesTheCopyThatStays() {
        var review = CleanupReview(groups: twoGroups(), kind: .duplicates)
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
        let review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        let plan = review.plan(stamps: stamps("b", "c"))
        XCTAssertEqual(plan.deletions, [])
        XCTAssertEqual(plan.changedGroups, 1)
    }

    func testAGroupThatChangedSinceTheScanIsLeftAlone() {
        let review = CleanupReview(groups: twoGroups(), kind: .duplicates)
        var now = stamps("a", "b", "c", "x", "y")
        now["a"] = 99
        XCTAssertEqual(review.plan(stamps: now).deletions, ["y"])
        XCTAssertEqual(review.plan(stamps: now).changedGroups, 1)
        now = stamps("a", "b", "c", "x", "y")
        now["y"] = 99
        XCTAssertEqual(review.plan(stamps: now).deletions, ["b", "c"])
    }

    func testCopiesThatAreAlreadyGoneAreNotAskedForAgain() {
        let review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        let plan = review.plan(stamps: stamps("a", "c"))
        XCTAssertEqual(plan.deletions, ["c"])
        XCTAssertEqual(plan.changedGroups, 0)
    }

    /// Giving the kept copy its place in an album can change its stamp. That was Gallery, not somebody else.
    func testGallerysOwnChangeToTheKeptCopyDoesNotCount() {
        var review = CleanupReview(groups: threeCopies(), kind: .duplicates)
        review.forget(["b"])
        var now = stamps("a", "c")
        now["a"] = 2
        XCTAssertEqual(review.plan(stamps: now).changedGroups, 1)
        review.restamp(["a": 2, "elsewhere": 7])
        XCTAssertEqual(review.plan(stamps: now).deletions, ["c"])
    }

    func testTheKeptCopyJoinsTheAlbumsOfTheDeletedOnes() {
        let plan = CleanupReview(groups: twoGroups(), kind: .duplicates).plan(stamps: stamps("a", "b", "c", "x", "y"))
        XCTAssertEqual(plan.joining(["b", "c", "other"]), ["a"], "once, though two of its copies go")
        XCTAssertEqual(plan.joining(["a", "b"]), [], "it is there already")
        XCTAssertEqual(plan.joining(["c", "y"]), ["a", "x"])
        XCTAssertEqual(plan.joining(["a", "x", "other"]), [])
        XCTAssertEqual(plan.joining([]), [])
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

    // MARK: Groups the owner keeps

    func testAKeptGroupIsLeftOutUntilItGrows() {
        var kept = KeptGroups()
        XCTAssertFalse(kept.covers(["a", "b"]))
        kept.add(["b", "a", "c"])
        XCTAssertTrue(kept.covers(["a", "b", "c"]))
        XCTAssertTrue(kept.covers(["c", "a"]), "what is left after one of them was deleted")
        XCTAssertFalse(kept.covers(["a", "b", "c", "d"]))
        kept.add(["x", "y"])
        XCTAssertFalse(kept.covers(["a", "x"]), "kept, but not with each other")
        kept.add(["a", "b", "c", "d"])
        XCTAssertEqual(kept.groups, [["x", "y"], ["a", "b", "c", "d"]], "the larger group replaces the smaller one")
        kept.add(["a", "b"])
        kept.add(["z"])
        kept.add([])
        XCTAssertEqual(kept.groups.count, 2)
        XCTAssertEqual(kept.ids, ["a", "b", "c", "d", "x", "y"])
    }

    func testKeptGroupsRoundTrip() throws {
        var kept = KeptGroups()
        kept.add(["a", "b"])
        kept.add(["x", "y", "z"])
        XCTAssertEqual(try KeptGroups.decode(try kept.encoded()), kept)
        XCTAssertEqual(try KeptGroups.decode(Data(#"{"version":1,"groups":[["a"],["b","c"]]}"#.utf8))?.groups, [["b", "c"]])
        XCTAssertNil(try KeptGroups.decode(Data(#"{"version":2,"anything":0}"#.utf8)), "a newer Gallery's file")
        XCTAssertThrowsError(try KeptGroups.decode(Data("junk".utf8)))
    }

    // MARK: Helpers

    private func item(
        _ id: String, isVideo: Bool = false, date: Double? = nil, pixels: Int = 0, worth: CopyWorth = [],
        content: String? = nil, bytes: Int64? = 10
    ) -> CopyCandidate {
        CopyCandidate(
            id: id, isVideo: isVideo, date: date, stamp: 1, pixelCount: pixels, worth: worth, content: content, byteCount: bytes
        )
    }

    /// Two of these share 100 minus the difference of their numbers out of 100 clear cells. Numbers up
    /// to 45 apart are similar when taken close together, and up to 10 apart always.
    private func look(_ first: Int) -> PictureLook {
        PictureLook(brighter: scatteredCells(first..<(first + 100)), darker: .zero)
    }

    private func copies(_ cluster: [LikelyCopy]) throws -> [CopyGroup] {
        try XCTUnwrap(CopyGrouping.duplicates(cluster))
    }

    /// Items whose files are all the same.
    private func identical(_ items: [CopyCandidate]) -> [CopyGroup] {
        CopyGrouping.duplicates(items.map { item in
            var item = item
            item.content = "same"
            return LikelyCopy(item: item)
        }) ?? []
    }

    /// One picture in the files the items name.
    private func saved(_ items: [CopyCandidate]) -> [CopyGroup] {
        [CopyGroup(items, kind: .duplicates)].compactMap { $0 }
    }

    /// Half dark, half light, with the light half made darker.
    private func picture(changedBy change: UInt8 = 0) throws -> PictureDetail {
        let side = PictureDetail.sampleSide
        return try XCTUnwrap(PictureDetail(drawing: (0..<(side * side)).flatMap { pixel -> [UInt8] in
            pixel % side < side / 2 ? [20, 20, 20, 255] : Array(repeating: 220 - change, count: 3) + [255]
        }))
    }

    /// The same picture with blocks of two by two cells 24 lighter or darker, as a tiny video's edges bleed.
    private func bled(_ detail: PictureDetail) throws -> PictureDetail {
        let side = PictureDetail.gridSize
        let brightness = detail.brightness.indices.map { index -> UInt8 in
            let change = (index % side / 2 + index / side / 2) % 2 == 0 ? 24 : -24
            return UInt8(clamping: Int(detail.brightness[index]) + change)
        }
        return PictureDetail(brightness: brightness, colors: detail.colors, isTelling: detail.isTelling)
    }

    /// `picture()` with every other cell of the closer look 16 lighter or darker, as a small copy's edges come out.
    private func checkered() throws -> PictureDetail {
        let side = PictureDetail.sampleSide
        return try XCTUnwrap(PictureDetail(drawing: (0..<(side * side)).flatMap { pixel -> [UInt8] in
            let (x, y) = (pixel % side, pixel / side)
            let light = (x < side / 2 ? 20 : 220) + ((x / 2 + y / 2) % 2 == 0 ? 16 : -16)
            return Array(repeating: UInt8(light), count: 3) + [255]
        }))
    }

    private func similar(_ items: [(CopyCandidate, Int)]) -> [CopyGroup] {
        CopyGrouping.similar(items.map { item, first in
            var item = item
            item.byteCount = nil
            return (item: item, look: look(first))
        }) ?? []
    }

    private func threeCopies() -> [CopyGroup] {
        identical([item("a", date: 1), item("b", date: 2), item("c", date: 3)])
    }

    private func twoGroups() -> [CopyGroup] {
        threeCopies() + identical([item("x", date: 1), item("y", date: 2)])
    }

    private func stamps(_ ids: String...) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
    }
}
