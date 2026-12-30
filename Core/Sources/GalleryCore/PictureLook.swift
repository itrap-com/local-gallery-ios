/// What a picture looks like at a glance: a hash small enough to compare with every other picture.
///
/// The picture is squeezed into a 16 x 16 grid of brightness values, and each cell keeps one of
/// three answers: clearly brighter than its surroundings, clearly darker, or neither. That ignores
/// recompression, resizing and lighting. The average color and the shape have to agree too.
///
/// Two looks prove little on their own: any two photos of a horizon agree quite well. Photos taken
/// minutes apart are another matter, so `isSimilar` asks for far less of them.
///
/// This is not the Android app's hash, which compares 9 x 8 cells with their neighbours. At that
/// size most pages of text look the same. `docs/adr/IOS-0001` has the measurements.
public struct PictureLook: Codable, Equatable, Sendable {
    /// One bit for each grid cell, row by row from the top, 16 bits to a row.
    typealias Cells = SIMD4<UInt64>

    let brighter: Cells
    let darker: Cells
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    /// Width divided by height.
    public let aspect: Double
    let isScreenshot: Bool
    /// The middle of the picture as if it were cropped, for finding edited copies. Empty for looks made without the
    /// picture.
    let views: [View]

    static let gridSize = 16
    private static let cellWidth = 9
    private static let cellHeight = 4

    /// The small drawing a look is computed from.
    public static let sampleWidth = gridSize * cellWidth
    public static let sampleHeight = gridSize * cellHeight

    /// How well the clear cells of two pictures have to agree, in percent: 100 is a perfect match,
    /// 0 is what unrelated pictures score.
    static let minAgreement = 90
    /// The same for two photos taken one soon after the other. Their grids are also compared moved by
    /// up to one cell, because nobody holds a camera quite still.
    static let minAgreementNearInTime = 55
    /// Up to this many seconds apart, two photos count as near in time.
    static let nearInTime = 300.0
    /// How far apart the average red, green or blue may be, out of 255. Cameras often expose the next
    /// shot differently.
    static let maxColorDistance = 48
    /// 3 %. A resized copy's sides are rounded to whole pixels, so its shape is never quite equal.
    static let maxAspectDifference = 0.03

    init(
        brighter: Cells,
        darker: Cells,
        red: UInt8 = 0,
        green: UInt8 = 0,
        blue: UInt8 = 0,
        aspect: Double = 1,
        isScreenshot: Bool = false,
        views: [View] = []
    ) {
        self.brighter = brighter
        self.darker = darker
        self.red = red
        self.green = green
        self.blue = blue
        self.aspect = aspect
        self.isScreenshot = isScreenshot
        self.views = views
    }

    /// Reads a picture squeezed into `sampleWidth` x `sampleHeight` RGBA bytes, row by row from the
    /// top. Returns nil when the sample has another size or the shape is unknown.
    public init?(rgba: [UInt8], aspect: Double, isScreenshot: Bool = false) {
        guard rgba.count == Self.sampleWidth * Self.sampleHeight * 4, aspect.isFinite, aspect > 0 else { return nil }
        let cellPixels = Self.cellWidth * Self.cellHeight
        var brightness: [Double] = []
        brightness.reserveCapacity(Self.gridSize * Self.gridSize)
        var totals = (red: 0, green: 0, blue: 0)
        var pixels = [Double](repeating: 0, count: Self.sampleWidth * Self.sampleHeight)
        for row in 0..<Self.gridSize {
            for column in 0..<Self.gridSize {
                var red = 0
                var green = 0
                var blue = 0
                for y in (row * Self.cellHeight)..<((row + 1) * Self.cellHeight) {
                    for x in (column * Self.cellWidth)..<((column + 1) * Self.cellWidth) {
                        let offset = (y * Self.sampleWidth + x) * 4
                        red += Int(rgba[offset])
                        green += Int(rgba[offset + 1])
                        blue += Int(rgba[offset + 2])
                        pixels[y * Self.sampleWidth + x] = Double(
                            299 * Int(rgba[offset]) + 587 * Int(rgba[offset + 1]) + 114 * Int(rgba[offset + 2])
                        ) / 1000
                    }
                }
                brightness.append(Double(299 * red + 587 * green + 114 * blue) / Double(1000 * cellPixels))
                totals.red += red
                totals.green += green
                totals.blue += blue
            }
        }
        let cells = Self.clearCells(brightness: brightness)
        let count = Self.sampleWidth * Self.sampleHeight
        self.init(
            brighter: cells.brighter,
            darker: cells.darker,
            red: UInt8(totals.red / count),
            green: UInt8(totals.green / count),
            blue: UInt8(totals.blue / count),
            aspect: aspect,
            isScreenshot: isScreenshot,
            views: Self.views(brightness: pixels, aspect: aspect)
        )
    }

    /// Marks the cells that stand out from the 7 x 7 cells around them by at least half the
    /// picture's own spread, and by at least one brightness level, so a plain picture has none.
    ///
    /// Near an edge the area shrinks to stay centered on its cell, so light that gets steadily
    /// brighter across the picture never counts.
    static func clearCells(brightness: [Double]) -> (brighter: Cells, darker: Cells) {
        let last = gridSize - 1
        var differences: [Double] = []
        differences.reserveCapacity(brightness.count)
        for row in 0...last {
            for column in 0...last {
                let down = min(3, row, last - row)
                let across = min(3, column, last - column)
                var sum = 0.0
                for y in (row - down)...(row + down) {
                    for x in (column - across)...(column + across) {
                        sum += brightness[y * gridSize + x]
                    }
                }
                let area = Double((2 * down + 1) * (2 * across + 1))
                differences.append(brightness[row * gridSize + column] - sum / area)
            }
        }
        let spread = (differences.reduce(0) { $0 + $1 * $1 } / Double(differences.count)).squareRoot()
        let limit = max(1, spread / 2)
        var brighter = Cells.zero
        var darker = Cells.zero
        for (index, difference) in differences.enumerated() {
            let bit = UInt64(1) << UInt64(index % 64)
            if difference > limit {
                brighter[index / 64] |= bit
            } else if difference < -limit {
                darker[index / 64] |= bit
            }
        }
        return (brighter, darker)
    }

    /// Whether two pictures look alike enough to review side by side. It is a suggestion, never
    /// proof: only the owner decides that one of them can go. `secondsApart` is the time between the
    /// two, or nil when it isn't known.
    public func isSimilar(to other: PictureLook, secondsApart: Double? = nil) -> Bool {
        LookMatcher(self).isSimilar(other, isNearInTime: secondsApart.map { abs($0) <= Self.nearInTime } ?? false)
    }

    /// Nothing in the picture stands out, as in a photo of a wall, so there is nothing to compare.
    public var isPlain: Bool { brighter == .zero && darker == .zero }
}

/// Compares one picture with many. The moved copies of its grid are worked out once.
struct LookMatcher {
    private struct Position {
        let brighter: PictureLook.Cells
        let darker: PictureLook.Cells
        /// The cells both grids cover in this position.
        let overlap: PictureLook.Cells
        let count: Int
    }

    private let look: PictureLook
    private let centered: Position
    private let moved: [Position]

    init(_ look: PictureLook) {
        self.look = look
        func position(_ row: Int, _ column: Int) -> Position {
            let brighter = look.brighter.moved(rows: row, columns: column)
            let darker = look.darker.moved(rows: row, columns: column)
            return Position(
                brighter: brighter,
                darker: darker,
                overlap: PictureLook.Cells(repeating: .max).moved(rows: row, columns: column),
                count: (brighter | darker).bitCount
            )
        }
        centered = position(0, 0)
        moved = (-1...1).flatMap { row in
            (-1...1).compactMap { column in row == 0 && column == 0 ? nil : position(row, column) }
        }
    }

    /// Whether two pictures look alike, judged by how long after each other they were taken.
    ///
    /// Screenshots get no allowance for time. Nobody reframes one, and two of the same app taken in a
    /// row differ only in their words.
    func isSimilar(_ other: PictureLook, isNearInTime: Bool) -> Bool {
        guard hasSameShape(other), hasColor(of: other, within: PictureLook.maxColorDistance) else { return false }
        guard isNearInTime, !look.isScreenshot, !other.isScreenshot else {
            return !look.isPlain && agrees(other, at: centered, percent: PictureLook.minAgreement)
        }
        if agrees(other, at: centered, percent: PictureLook.minAgreementNearInTime) { return true }
        // A picture moved by a cell still agrees a little where it is; most unrelated ones stop here.
        guard agrees(other, at: centered, percent: 0) else { return false }
        return moved.contains { agrees(other, at: $0, percent: PictureLook.minAgreementNearInTime) }
    }

    /// Whether the other picture may be this one, saved again. `PictureDetail` or the files decide.
    func mayBeCopy(_ other: PictureLook) -> Bool {
        hasSameShape(other) && hasColor(of: other, within: PictureDetail.maxColorDifference)
            && !look.isPlain && agrees(other, at: centered, percent: PictureLook.minAgreement)
    }

    private func hasSameShape(_ other: PictureLook) -> Bool {
        abs(look.aspect - other.aspect) <= PictureLook.maxAspectDifference * max(look.aspect, other.aspect)
    }

    private func hasColor(of other: PictureLook, within limit: Int) -> Bool {
        func isClose(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) <= limit }
        return isClose(look.red, other.red) && isClose(look.green, other.green) && isClose(look.blue, other.blue)
    }

    /// The share of clear cells that say the same in both pictures, less the share that say the
    /// opposite, measured against how many clear cells the two have (a cosine).
    private func agrees(_ other: PictureLook, at position: Position, percent: Int) -> Bool {
        let brighter = other.brighter & position.overlap
        let darker = other.darker & position.overlap
        let count = (brighter | darker).bitCount
        // Two plain pictures look alike; a plain one and one with something in it don't.
        if count == 0 || position.count == 0 { return count == position.count }
        let same = ((position.brighter & brighter) | (position.darker & darker)).bitCount
        let opposite = ((position.brighter & darker) | (position.darker & brighter)).bitCount
        let score = same - opposite
        return score > 0 && score * score * 10_000 >= percent * percent * count * position.count
    }
}

extension SIMD4<UInt64> {
    var bitCount: Int {
        self[0].nonzeroBitCount + self[1].nonzeroBitCount + self[2].nonzeroBitCount + self[3].nonzeroBitCount
    }

    /// The grid moved down by `rows` and right by `columns`, each -1, 0 or 1. Cells that leave the
    /// grid are dropped, and the ones that come in are empty.
    fileprivate func moved(rows: Int, columns: Int) -> Self {
        var cells = self
        if rows > 0 {
            cells = (cells &<< 16) | (Self(0, cells[0], cells[1], cells[2]) &>> 48)
        } else if rows < 0 {
            cells = (cells &>> 16) | (Self(cells[1], cells[2], cells[3], 0) &<< 48)
        }
        if columns > 0 {
            cells = (cells &<< 1) & Self(repeating: 0xFFFE_FFFE_FFFE_FFFE)
        } else if columns < 0 {
            cells = (cells &>> 1) & Self(repeating: 0x7FFF_7FFF_7FFF_7FFF)
        }
        return cells
    }
}
