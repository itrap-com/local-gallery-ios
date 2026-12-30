import Foundation
import XCTest
@testable import GalleryCore

final class PictureLookTests: XCTestCase {
    // MARK: Clear cells

    func testAPlainPictureHasNoClearCells() {
        let cells = PictureLook.clearCells(brightness: grid { _, _ in 128 })
        XCTAssertEqual(cells.brighter, .zero)
        XCTAssertEqual(cells.darker, .zero)
        // Sensor noise of less than one level isn't something in the picture.
        let noisy = PictureLook.clearCells(brightness: grid { x, y in (x + y) % 2 == 0 ? 100 : 100.8 })
        XCTAssertEqual(noisy.brighter, .zero)
    }

    func testBitsFollowRowsFromTheTopLeft() {
        func brightSpot(_ column: Int, _ row: Int) -> PictureLook.Cells {
            PictureLook.clearCells(brightness: grid { x, y in x == column && y == row ? 255 : 0 }).brighter
        }
        XCTAssertEqual(brightSpot(1, 1), PictureLook.Cells(1 << 17, 0, 0, 0))
        XCTAssertEqual(brightSpot(14, 1), PictureLook.Cells(1 << 30, 0, 0, 0))
        XCTAssertEqual(brightSpot(1, 4), PictureLook.Cells(0, 1 << 1, 0, 0))
        XCTAssertEqual(brightSpot(14, 14), PictureLook.Cells(0, 0, 0, 1 << 46))
        XCTAssertEqual(brightSpot(0, 0), .zero, "a corner has no surroundings to stand out from")
    }

    func testUnevenLightDoesNotCount() {
        // Light from one corner and a single bright spot: only the spot is something in the picture.
        let cells = PictureLook.clearCells(brightness: grid { x, y in
            Double(60 + 4 * x + 5 * y) + (x == 8 && y == 8 ? 40 : 0)
        })
        XCTAssertEqual(cells.brighter, PictureLook.Cells(0, 0, 1 << 8, 0))
        XCTAssertEqual(cells.darker, .zero)
    }

    // MARK: Reading a drawing

    func testAverageColorAndAspectComeFromTheDrawing() throws {
        let look = try XCTUnwrap(PictureLook(rgba: drawing { _, _ in (200, 100, 50) }, aspect: 1.5))
        XCTAssertEqual([look.red, look.green, look.blue], [200, 100, 50])
        XCTAssertEqual(look.aspect, 1.5)
        XCTAssertTrue(look.isPlain)
    }

    func testRowsAreReadFromTheTop() throws {
        let spot = drawing { x, y in (18..<27).contains(x) && (8..<12).contains(y) ? (255, 255, 255) : (0, 0, 0) }
        let look = try XCTUnwrap(PictureLook(rgba: spot, aspect: 1))
        XCTAssertEqual(look.brighter, PictureLook.Cells(1 << 34, 0, 0, 0), "third cell of the third row")
    }

    func testWrongSizesAndUnknownShapesAreRefused() {
        XCTAssertNil(PictureLook(rgba: [UInt8](repeating: 0, count: 100), aspect: 1))
        XCTAssertNil(PictureLook(rgba: drawing { _, _ in (0, 0, 0) }, aspect: 0))
        XCTAssertNil(PictureLook(rgba: drawing { _, _ in (0, 0, 0) }, aspect: .nan))
    }

    // MARK: Similarity

    func testRecompressionAndOtherLightStaySimilar() throws {
        let original = try scene()
        XCTAssertTrue(original.isSimilar(to: try scene { x, y in (x * 7 + y * 13) % 9 - 4 }))
        XCTAssertTrue(original.isSimilar(to: try scene { _, _ in -14 }))
        XCTAssertTrue(original.isSimilar(to: try scene { x, _ in x / 8 - 9 }), "light falling in from the side")
    }

    func testASlightlyDifferentFrameStaysSimilar() throws {
        let original = try scene()
        XCTAssertTrue(original.isSimilar(to: try scene(left: 5, top: 0), secondsApart: 20))
        XCTAssertTrue(original.isSimilar(to: try scene(left: 9, top: 4), secondsApart: 20))
        XCTAssertTrue(original.isSimilar(to: try scene(left: -9, top: -4), secondsApart: 20))
        XCTAssertFalse(original.isSimilar(to: try scene(left: 60, top: 20), secondsApart: 20))
    }

    /// Any two sunsets look alike. Only time tells two tries at one shot from two evenings.
    func testAnotherFrameOnAnotherDayIsNotSimilar() throws {
        let original = try scene()
        XCTAssertFalse(original.isSimilar(to: try scene(left: 9, top: 4)))
        XCTAssertFalse(original.isSimilar(to: try scene(left: 9, top: 4), secondsApart: 86_400))
        XCTAssertFalse(original.isSimilar(to: try scene(left: 9, top: 4), secondsApart: -86_400))
    }

    func testAMirroredPictureIsDifferent() throws {
        let mirrored = try XCTUnwrap(PictureLook(rgba: drawing { x, y in Self.light(143 - x, y) }, aspect: 4.0 / 3))
        XCTAssertFalse(try scene().isSimilar(to: mirrored, secondsApart: 1))
    }

    /// The case that rules out Android's smaller hash: every page has the same margins and the same
    /// grey, and only the words differ.
    func testDifferentPagesOfTextAreNotSimilar() throws {
        let pages = try (0..<12).map { try page(seed: UInt64($0) + 1) }
        var confused = 0
        for first in pages.indices {
            for second in pages.indices where second > first {
                XCTAssertFalse(pages[first].isSimilar(to: pages[second]), "pages \(first) and \(second)")
                confused += pages[first].isSimilar(to: pages[second], secondsApart: 30) ? 1 : 0
            }
            XCTAssertTrue(pages[first].isSimilar(to: pages[first]))
        }
        // Pages scanned in a row need to agree less. About one pair in 130 does by chance, which is one
        // reason why nothing similar is ever selected for the owner.
        XCTAssertLessThanOrEqual(confused, 1, "of 66 pairs")
    }

    /// Two chats differ only in their words, and nobody reframes a screenshot. So being taken in a row
    /// is no excuse.
    func testScreenshotsHaveToMatchInPlace() throws {
        func shot(left: Int = 0, isScreenshot: Bool) throws -> PictureLook {
            let pixels = drawing { x, y in Self.light(x + left, y) }
            return try XCTUnwrap(PictureLook(rgba: pixels, aspect: 4.0 / 3, isScreenshot: isScreenshot))
        }
        let screen = try shot(isScreenshot: true)
        XCTAssertTrue(screen.isSimilar(to: try shot(isScreenshot: false), secondsApart: 1), "a copy saved from a message")
        XCTAssertTrue(try shot(isScreenshot: false).isSimilar(to: try shot(left: 9, isScreenshot: false), secondsApart: 1))
        XCTAssertFalse(screen.isSimilar(to: try shot(left: 9, isScreenshot: true), secondsApart: 1))
        XCTAssertFalse(screen.isSimilar(to: try shot(left: 9, isScreenshot: false), secondsApart: 1))
        XCTAssertFalse(try shot(isScreenshot: false).isSimilar(to: try shot(left: 9, isScreenshot: true), secondsApart: 1))
    }

    /// The limits the decision record names, one step on either side of each.
    func testPhotosTakenMinutesApartHaveToAgreeByHalfAndABit() {
        XCTAssertTrue(look(0).isSimilar(to: look(45), secondsApart: 300), "55 of 100 clear cells agree")
        XCTAssertFalse(look(0).isSimilar(to: look(46), secondsApart: 300))
        XCTAssertTrue(look(0).isSimilar(to: look(45), secondsApart: -300), "in either order")
        XCTAssertFalse(look(0).isSimilar(to: look(45), secondsApart: 300.5))
        XCTAssertFalse(look(0).isSimilar(to: look(45), secondsApart: -300.5))
    }

    func testAllOthersHaveToAgreeAlmostPerfectly() {
        XCTAssertTrue(look(0).isSimilar(to: look(10)), "90 of 100 clear cells agree")
        XCTAssertFalse(look(0).isSimilar(to: look(11)))
        XCTAssertTrue(look(0).isSimilar(to: look(10), secondsApart: 9e9))
        XCTAssertFalse(look(0).isSimilar(to: look(11), secondsApart: 9e9))
    }

    func testOneScreenshotIsEnoughForTheStricterLimit() {
        for (first, second) in [(true, true), (true, false), (false, true)] {
            XCTAssertTrue(look(0, isScreenshot: first).isSimilar(to: look(10, isScreenshot: second), secondsApart: 1))
            XCTAssertFalse(look(0, isScreenshot: first).isSimilar(to: look(11, isScreenshot: second), secondsApart: 1))
        }
        XCTAssertTrue(look(0).isSimilar(to: look(11), secondsApart: 1))
    }

    func testCellsThatSayTheOppositeCountAgainstAMatch() {
        let without = PictureLook(brighter: scatteredCells(0..<60), darker: .zero)
        let against = PictureLook(brighter: scatteredCells(0..<60), darker: scatteredCells(60..<100))
        XCTAssertTrue(look(0).isSimilar(to: without, secondsApart: 1))
        XCTAssertFalse(look(0).isSimilar(to: against, secondsApart: 1), "60 agree and 40 say the opposite, which leaves 20")
    }

    func testEachColorMayDifferByFortyEight() {
        func tinted(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> PictureLook {
            PictureLook(brighter: .init(9, 9, 9, 9), darker: .zero, red: red, green: green, blue: blue)
        }
        let base = tinted(100, 100, 100)
        for seconds in [nil, 1.0] {
            for near in [tinted(148, 100, 100), tinted(100, 52, 100), tinted(100, 100, 148)] {
                XCTAssertTrue(base.isSimilar(to: near, secondsApart: seconds))
            }
            for far in [tinted(149, 100, 100), tinted(100, 51, 100), tinted(100, 100, 149)] {
                XCTAssertFalse(base.isSimilar(to: far, secondsApart: seconds))
            }
        }
    }

    /// Nothing in them can be compared, so only two taken in a row count, such as pictures of a pocket.
    func testPlainPicturesMatchByColorWhenTakenTogether() {
        func plain(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> PictureLook {
            PictureLook(brighter: .zero, darker: .zero, red: red, green: green, blue: blue, aspect: 1.5)
        }
        XCTAssertTrue(plain(200, 190, 180).isSimilar(to: plain(180, 170, 160), secondsApart: 5))
        XCTAssertFalse(plain(200, 190, 180).isSimilar(to: plain(180, 170, 160)))
        XCTAssertFalse(plain(200, 190, 180).isSimilar(to: plain(200, 190, 180), secondsApart: 301))
        XCTAssertFalse(plain(200, 190, 180).isSimilar(to: plain(90, 140, 230), secondsApart: 5))
        let withSomething = PictureLook(brighter: .init(0, 7, 0, 0), darker: .zero, red: 200, green: 190, blue: 180, aspect: 1.5)
        for seconds in [nil, 5.0] {
            XCTAssertFalse(plain(200, 190, 180).isSimilar(to: withSomething, secondsApart: seconds))
            XCTAssertFalse(withSomething.isSimilar(to: plain(200, 190, 180), secondsApart: seconds))
        }
    }

    func testTheOppositePictureIsNotSimilar() {
        let look = PictureLook(brighter: .init(0xFF0F, 0, 0, 0), darker: .init(0, 0xF0FF, 0, 0))
        let negative = PictureLook(brighter: look.darker, darker: look.brighter)
        XCTAssertTrue(look.isSimilar(to: look, secondsApart: 1))
        XCTAssertFalse(look.isSimilar(to: negative, secondsApart: 1))
    }

    func testShapeHasToAgreeButRoundingDoesNotMatter() {
        func look(_ width: Double, _ height: Double) -> PictureLook {
            PictureLook(brighter: .init(9, 9, 9, 9), darker: .zero, aspect: width / height)
        }
        XCTAssertTrue(look(4032, 3024).isSimilar(to: look(1023, 768)))
        XCTAssertFalse(look(4032, 3024).isSimilar(to: look(3024, 4032)))
        XCTAssertFalse(look(4032, 3024).isSimilar(to: look(3024, 3024)))
        XCTAssertTrue(look(1000, 1000).isSimilar(to: look(971, 1000)), "under 3 % apart")
        XCTAssertFalse(look(1000, 1000).isSimilar(to: look(969, 1000)))
    }

    func testSimilarityWorksBothWays() throws {
        let looks = try (0..<6).map { try scene(left: $0 * 4, top: $0) } + (1...6).map { try page(seed: UInt64($0)) }
        for a in looks {
            for b in looks {
                XCTAssertEqual(a.isSimilar(to: b), b.isSimilar(to: a))
                XCTAssertEqual(a.isSimilar(to: b, secondsApart: 9), b.isSimilar(to: a, secondsApart: -9))
            }
        }
    }

    // MARK: Helpers

    /// Two of these share 100 minus the difference of their numbers out of 100 clear cells.
    private func look(_ first: Int, isScreenshot: Bool = false) -> PictureLook {
        PictureLook(brighter: scatteredCells(first..<(first + 100)), darker: .zero, isScreenshot: isScreenshot)
    }

    private func grid(_ value: (_ column: Int, _ row: Int) -> Double) -> [Double] {
        (0..<256).map { value($0 % 16, $0 / 16) }
    }

    private func drawing(_ color: (_ x: Int, _ y: Int) -> (Int, Int, Int)) -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<PictureLook.sampleHeight {
            for x in 0..<PictureLook.sampleWidth {
                let (red, green, blue) = color(x, y)
                bytes += [red, green, blue].map { UInt8(min(max($0, 0), 255)) } + [255]
            }
        }
        return bytes
    }

    /// A made-up scene without repeats, defined beyond its edges so it can be reframed.
    private static func light(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let (u, v) = (Double(x) / 144, Double(y) / 64)
        var value = 120 + 45 * sin(7 * u + 2 * v) * cos(5 * v - u)
        for (cx, cy, size, height) in [(0.2, 0.3, 0.08, 70.0), (0.65, 0.2, 0.06, -60), (0.8, 0.75, 0.1, 55), (0.4, 0.8, 0.07, -70)] {
            value += height * exp(-((u - cx) * (u - cx) + (v - cy) * (v - cy)) / (size * size))
        }
        return (Int(value), Int(value / 2) + 40, 220 - Int(value / 2))
    }

    private func scene(left: Int = 0, top: Int = 0, change: (Int, Int) -> Int = { _, _ in 0 }) throws -> PictureLook {
        try XCTUnwrap(PictureLook(rgba: drawing { x, y in
            let (red, green, blue) = Self.light(x + left, y + top)
            let extra = change(x, y)
            return (red + extra, green + extra, blue + extra)
        }, aspect: 4.0 / 3))
    }

    /// Lines of words of random length on a light page, with the same margins every time.
    private func page(seed: UInt64) throws -> PictureLook {
        var random = Lottery(seed: seed)
        var ink = Set<Int>()
        var y = 5
        while y < 59 {
            if random.next(below: 6) == 0 { y += 4; continue }
            var x = 9
            let end = random.next(below: 4) == 0 ? 40 + random.next(below: 70) : 118 + random.next(below: 17)
            while x < end {
                let word = 3 + random.next(below: 9)
                for dx in 0..<word where x + dx < end {
                    ink.insert(y * 144 + x + dx)
                    ink.insert((y + 1) * 144 + x + dx)
                }
                x += word + 2
            }
            y += 3
        }
        return try XCTUnwrap(PictureLook(rgba: drawing { x, y in
            ink.contains(y * 144 + x) ? (90, 90, 90) : (248, 248, 244)
        }, aspect: 4.0 / 3))
    }
}

/// Some of a grid's 256 cells, spread over it at random but the same way in every run. Looks made
/// from overlapping ranges agree in exactly the cells the ranges share.
func scatteredCells(_ range: Range<Int>) -> PictureLook.Cells {
    var cells = Array(0..<256)
    var random = Lottery(seed: 1)
    for index in cells.indices.reversed() {
        cells.swapAt(index, random.next(below: index + 1))
    }
    return cells[range].reduce(into: PictureLook.Cells.zero) { grid, cell in
        grid[cell / 64] |= 1 << UInt64(cell % 64)
    }
}

/// Random numbers that are the same in every run.
struct Lottery {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next(below limit: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value &>> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value &>> 31)) % UInt64(limit))
    }
}
