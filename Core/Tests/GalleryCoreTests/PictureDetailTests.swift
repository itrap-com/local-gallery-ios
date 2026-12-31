import XCTest
@testable import GalleryCore

/// The closer look that tells a picture saved again from another shot. The limits come from
/// measurements on real photos, which `docs/adr/IOS-0001` lists.
final class PictureDetailTests: XCTestCase {
    func testACellHoldsTheBrightnessOfItsPixels() throws {
        let detail = try detail { x, y in
            x < 2 && y < 2 ? (x == 0 ? (255, 255, 255) : (0, 0, 0)) : x == 255 && y == 255 ? (0, 200, 0) : (0, 0, 0)
        }
        XCTAssertEqual(detail.brightness.count, 128 * 128)
        XCTAssertEqual(detail.brightness[0], 127, "two white pixels and two black ones")
        XCTAssertEqual(detail.brightness[1], 0)
        XCTAssertEqual(detail.brightness.last, 29, "a quarter of 200 green, which counts for 58.7 %")
    }

    func testColorsAreReadRowByRowFromTheTop() throws {
        let detail = try detail { x, y in y < 16 ? (x < 16 ? (10, 20, 30) : (40, 50, 60)) : (70, 80, 90) }
        XCTAssertEqual(detail.colors.count, 16 * 16 * 3)
        XCTAssertEqual(Array(detail.colors[0..<6]), [10, 20, 30, 40, 50, 60])
        XCTAssertEqual(Array(detail.colors[48..<51]), [70, 80, 90], "the second row of cells")
    }

    func testAnotherSizeIsRefused() {
        XCTAssertNil(PictureDetail(drawing: []))
        for count in [256 * 256 * 4 - 1, 256 * 256 * 4 + 1, 512 * 512 * 4] {
            XCTAssertNil(PictureDetail(drawing: [UInt8](repeating: 0, count: count)))
        }
    }

    func testAPictureOfTheDrawingsSizeIsReadAsItIs() throws {
        let side = PictureDetail.sampleSide
        let bytes = (0..<(side * side * 4)).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 977) }
        let drawn = try XCTUnwrap(PictureDetail(drawing: bytes))
        let read = try XCTUnwrap(PictureDetail(rgba: bytes, width: side, height: side))
        XCTAssertEqual(read.brightness, drawn.brightness)
        XCTAssertEqual(read.colors, drawn.colors)
    }

    func testTooFewOrTooManyBytesAreRefused() {
        let bytes = [UInt8](repeating: 200, count: 30 * 20 * 4)
        XCTAssertNotNil(PictureDetail(rgba: bytes, width: 30, height: 20))
        XCTAssertNil(PictureDetail(rgba: bytes, width: 30, height: 21))
        XCTAssertNil(PictureDetail(rgba: bytes, width: 29, height: 20))
        XCTAssertNil(PictureDetail(rgba: [], width: 0, height: 20))
        XCTAssertNil(PictureDetail(rgba: [], width: 20, height: 0))
        XCTAssertNil(PictureDetail(rgba: bytes, width: -30, height: -20))
    }

    /// iOS's small versions of one picture have many sizes, and nobody knows how well they are made.
    func testEverySizeOfAPictureIsTheSamePicture() throws {
        let original = try version(1024, 768)
        XCTAssertTrue(original.isTelling)
        for (width, height) in [(640, 480), (342, 256)] {
            XCTAssertTrue(original.showsSamePicture(as: try version(width, height)), "\(width) x \(height)")
        }
        for (width, height) in [(801, 600), (600, 450)] {
            let crude = try version(width, height, isCrude: true)
            XCTAssertTrue(original.showsSamePicture(as: crude), "\(width) x \(height), made by leaving pixels out")
        }
        let moved = try version(600, 450, isCrude: true, shift: 0.005)
        XCTAssertFalse(original.showsSamePicture(as: moved), "moved by half a percent")
        XCTAssertTrue(try version(480, 640).showsSamePicture(as: try version(300, 400)), "upright")
    }

    /// One white column in a black picture that is twice as wide as the drawing. It counts three times as
    /// much for the pixel it belongs to as for the one next to it.
    func testPixelsFartherAwayCountLess() throws {
        let (width, height) = (2 * PictureDetail.sampleSide, PictureDetail.sampleSide)
        let bytes = (0..<(width * height)).flatMap { pixel -> [UInt8] in
            pixel % width == 3 ? [255, 255, 255, 255] : [0, 0, 0, 255]
        }
        let detail = try XCTUnwrap(PictureDetail(rgba: bytes, width: width, height: height))
        XCTAssertEqual(Array(detail.brightness.prefix(4)), [48, 16, 0, 0])
    }

    /// A flat or tiny picture has fewer pixels than the drawing, and every one of them still counts.
    func testASmallPictureIsSpreadOverTheDrawing() throws {
        let dot = try XCTUnwrap(PictureDetail(rgba: [10, 20, 30, 255], width: 1, height: 1))
        XCTAssertEqual(Set(dot.brightness), [18])
        XCTAssertEqual(Array(dot.colors.prefix(3)), [10, 20, 30])
        let white: [UInt8] = [255, 255, 255, 255], black: [UInt8] = [0, 0, 0, 255]
        let pair = try XCTUnwrap(PictureDetail(rgba: white + black, width: 2, height: 1))
        XCTAssertEqual(pair.brightness.first, 255)
        XCTAssertEqual(pair.brightness.last, 0)
        XCTAssertEqual(pair.brightness[63], 128, accuracy: 2, "halfway from one to the other")
        XCTAssertEqual(pair.brightness[127], 0, "the end of the first row")
    }

    func testAPictureSavedAgainIsTheSamePicture() throws {
        let original = try scene()
        XCTAssertTrue(original.showsSamePicture(as: original))
        XCTAssertTrue(original.showsSamePicture(as: try scene { x, y in (x * 7 + y * 13) % 11 - 5 }), "harder compression")
        XCTAssertTrue(original.showsSamePicture(as: try scene { _, _ in -6 }), "a touch darker")
    }

    func testAnotherShotIsAnotherPicture() throws {
        let original = try scene()
        XCTAssertFalse(original.showsSamePicture(as: try scene(left: 1)), "moved by less than half a percent")
        XCTAssertFalse(original.showsSamePicture(as: try scene(top: 2)))
        XCTAssertFalse(original.showsSamePicture(as: try scene { _, _ in -20 }), "exposed differently")
    }

    /// A small copy's edges come out a little off, here in every other cell. In cells twice as large that
    /// evens out, but another shot or another exposure still differs.
    func testASmallCopyIsComparedInLargerCells() throws {
        let original = try scene()
        // The scene keeps about two thirds of a change in its brightness, so 24 becomes 16.
        let blurred = try scene { x, y in (x / 2 + y / 2) % 2 == 0 ? 24 : -24 }
        XCTAssertFalse(original.showsSamePicture(as: blurred))
        XCTAssertTrue(original.showsSamePicture(as: blurred, in: .coarse))
        XCTAssertTrue(blurred.showsSamePicture(as: original, in: .coarse))
        XCTAssertFalse(original.showsSamePicture(as: try scene(left: 4), in: .coarse), "moved by 1.5 %")
        XCTAssertFalse(original.showsSamePicture(as: try scene { _, _ in -20 }, in: .coarse), "exposed differently")
    }

    /// A tiny video's edges bleed over several cells. Rough cells, four times as large with wider limits,
    /// even that out; another shot still differs.
    func testATinyCopyIsComparedInRoughCells() throws {
        let original = try scene()
        // Blocks of two by two cells, 36 lighter or darker, which the scene keeps as 24.
        let bled = try scene { x, y in (x / 4 + y / 4) % 2 == 0 ? 36 : -36 }
        XCTAssertFalse(original.showsSamePicture(as: bled, in: .coarse))
        XCTAssertTrue(original.showsSamePicture(as: bled, in: .rough))
        XCTAssertTrue(bled.showsSamePicture(as: original, in: .rough))
        XCTAssertFalse(original.showsSamePicture(as: try scene(left: 8), in: .rough), "moved by 3 %")
        XCTAssertFalse(original.showsSamePicture(as: try scene { _, _ in -45 }, in: .rough), "exposed differently")
    }

    func testRoughCellsHoldTheRoundedAverageOfEachColor() {
        var colors = [UInt8](repeating: 0, count: 16 * 16 * 3)
        // The first cell of the first two rows, red, green and blue.
        colors[0...5] = [10, 20, 30, 11, 21, 31]
        colors[48...53] = [12, 22, 32, 13, 23, 33]
        let pooled = PictureDetail.pooled(colors, side: 16, channels: 3, by: 2)
        XCTAssertEqual(pooled.count, 8 * 8 * 3)
        XCTAssertEqual(Array(pooled[0...2]), [12, 22, 32], "46 / 4 rounds to 12")
        XCTAssertEqual(PictureDetail.pooled([UInt8](repeating: 7, count: 128 * 128), side: 128, by: 4).count, 32 * 32)
    }

    func testLargerCellsHoldTheRoundedAverage() {
        var cells = [UInt8](repeating: 0, count: 128 * 128)
        cells[0] = 1
        cells[1] = 2
        cells[128] = 3
        cells[129] = 4
        cells[127] = 200
        cells[128 * 127 + 127] = 255
        let halved = PictureDetail.halved(cells)
        XCTAssertEqual(halved.count, 64 * 64)
        XCTAssertEqual(halved[0], 3, "10 / 4 rounds to 3")
        XCTAssertEqual(halved[63], 50)
        XCTAssertEqual(halved.last, 64)
    }

    /// Such as the other digit of a clock: three by five cells out of 128 by 128.
    func testOneSmallChangeIsEnough() throws {
        let original = try scene()
        XCTAssertFalse(original.showsSamePicture(as: try scene { x, y in
            (100..<106).contains(x) && (40..<50).contains(y) ? 30 : 0
        }))
    }

    /// The comparison doesn't go row by row, and must not leave anything out.
    func testEveryCellAndEveryColorCounts() throws {
        let plain = [UInt8](repeating: 100, count: 128 * 128)
        let gray = [UInt8](repeating: 100, count: 16 * 16 * 3)
        let original = PictureDetail(brightness: plain, colors: gray, isTelling: true)
        XCTAssertTrue(original.showsSamePicture(as: original))
        for cell in plain.indices {
            var other = plain
            other[cell] = 120
            XCTAssertFalse(original.showsSamePicture(as: PictureDetail(brightness: other, colors: gray, isTelling: true)))
        }
        for cell in gray.indices {
            var other = gray
            other[cell] = 110
            XCTAssertFalse(original.showsSamePicture(as: PictureDetail(brightness: plain, colors: other, isTelling: true)))
        }
    }

    /// The limits the decision record names, one step on either side of each.
    func testBrightnessMayDifferByTwelve() throws {
        func spot(_ light: Int) throws -> PictureDetail {
            try detail { x, y in x < 128 ? (20, 20, 20) : (200..<202).contains(x) && (10..<12).contains(y) ? (light, light, light) : (100, 100, 100) }
        }
        XCTAssertTrue(try spot(100).showsSamePicture(as: try spot(112)))
        XCTAssertTrue(try spot(112).showsSamePicture(as: try spot(100)))
        XCTAssertFalse(try spot(100).showsSamePicture(as: try spot(113)))
    }

    /// Red, green and blue that keep the brightness: a photo and its black-and-white version.
    func testColorsMayDifferByEight() throws {
        func tinted(_ red: Int, _ green: Int, _ blue: Int) throws -> PictureDetail {
            try detail { x, _ in x < 128 ? (20, 20, 20) : (red, green, blue) }
        }
        let gray = try tinted(100, 100, 100)
        for close in [(108, 100, 100), (100, 92, 100), (100, 100, 108)] {
            XCTAssertTrue(gray.showsSamePicture(as: try tinted(close.0, close.1, close.2)))
        }
        for apart in [(109, 96, 100), (104, 91, 120), (100, 98, 109)] {
            XCTAssertFalse(gray.showsSamePicture(as: try tinted(apart.0, apart.1, apart.2)))
        }
    }

    /// Two photos of the night sky differ by next to nothing, so only their files can tell.
    func testAPlainPictureTellsNothing() throws {
        func edge(_ step: Int, isLevel: Bool = false) throws -> PictureDetail {
            try detail { x, y in (isLevel ? y : x) < 128 ? (10, 10, 10) : (10 + step, 10 + step, 10 + step) }
        }
        XCTAssertFalse(try edge(0).isTelling)
        XCTAssertFalse(try edge(47).isTelling)
        XCTAssertTrue(try edge(48).isTelling)
        XCTAssertTrue(try edge(48, isLevel: true).isTelling)
        XCTAssertFalse(try edge(47).showsSamePicture(as: try edge(47)))
        XCTAssertFalse(try edge(48).showsSamePicture(as: try edge(47)))
        XCTAssertFalse(try edge(47).showsSamePicture(as: try edge(48)))
        let slope = try detail { x, _ in (x, x, x) }
        XCTAssertFalse(slope.isTelling, "the end of one row and the start of the next aren't neighbors")
    }

    // MARK: Helpers

    /// Three boxes on gray, at any size. A pixel shows how much of it a box covers, or just what is in its
    /// middle.
    private func version(
        _ width: Int, _ height: Int, isCrude: Bool = false, shift: Double = 0
    ) throws -> PictureDetail {
        func covered(_ range: ClosedRange<Double>, _ size: Int) -> [Double] {
            (0..<size).map { pixel in
                let (first, end) = (Double(pixel) / Double(size), Double(pixel + 1) / Double(size))
                guard !isCrude else { return range.contains((first + end) / 2) ? 1 : 0 }
                return max(0, min(end, range.upperBound) - max(first, range.lowerBound)) * Double(size)
            }
        }
        let boxes = [(0.2...0.45, 0.3...0.8, 100.0), (0.55...0.9, 0.15...0.55, -60.0), (0.6...0.9, 0.82...0.86, 80.0)]
            .map { box in
                let across = (box.0.lowerBound + shift)...(box.0.upperBound + shift)
                return (across: covered(across, width), down: covered(box.1, height), light: box.2)
            }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                var light = 90.0
                for box in boxes {
                    light += box.light * box.down[row] * box.across[column]
                }
                bytes += [UInt8(light), UInt8(light), UInt8(light / 2), 255]
            }
        }
        return try XCTUnwrap(PictureDetail(rgba: bytes, width: width, height: height))
    }

    private func detail(_ color: (_ x: Int, _ y: Int) -> (Int, Int, Int)) throws -> PictureDetail {
        let side = PictureDetail.sampleSide
        var bytes: [UInt8] = []
        bytes.reserveCapacity(side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let (red, green, blue) = color(x, y)
                for value in [red, green, blue] {
                    bytes.append(UInt8(min(max(value, 0), 255)))
                }
                bytes.append(255)
            }
        }
        return try XCTUnwrap(PictureDetail(drawing: bytes))
    }

    /// A made-up scene with a few sharp edges, defined beyond its frame so it can be reframed.
    private func scene(left: Int = 0, top: Int = 0, change: (Int, Int) -> Int = { _, _ in 0 }) throws -> PictureDetail {
        try detail { x, y in
            let (column, row) = (x + left, y + top)
            var light = 90 + (column * 3 + row * 5) % 40
            if (60..<120).contains(column), (80..<200).contains(row) { light = 210 }
            if (150..<230).contains(column), (30..<90).contains(row) { light = 25 }
            let value = light + change(x, y)
            return (value, value * 3 / 4, 220 - value / 2)
        }
    }
}
