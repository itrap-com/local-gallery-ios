import Dispatch
import Foundation

/// How one picture was turned to make another, as far as a look can tell.
public enum Orientation: Sendable, Equatable {
    /// The turn that brings the second back to the first.
    var undone: Orientation {
        switch self {
        case .same: .same
        case .mirrored: .mirrored
        case .turnedLeft: .turnedRight
        case .turnedRight: .turnedLeft
        }
    }

    case same
    /// Flipped left to right, as a selfie often is.
    case mirrored
    /// Turned a quarter to the left (counterclockwise).
    case turnedLeft
    case turnedRight
}

/// A pair of pictures that may be one photo edited: in color or light, cropped, mirrored or turned. Only a
/// closer look decides, with `PictureDetail.isEdit`.
public struct PossibleEdit: Sendable, Equatable {
    /// Positions in the list that was searched.
    public let first: Int
    public let second: Int
    /// `second` looks like `first` turned in this way.
    public let orientation: Orientation
}

extension PictureLook {
    /// The middle of the picture, as if it had been cropped: 90, 80 and 70 % of it in both directions, and the
    /// largest square in it when the picture isn't square. A crop of a photo then meets the look of the same part of
    /// the photo.
    struct View: Codable, Equatable, Sendable {
        let brighter: Cells
        let darker: Cells
        let aspect: Double
    }

    static let zooms = [0.9, 0.8, 0.7]

    /// Works out the views from the brightness of every pixel of the sample, row by row from the top.
    static func views(brightness: [Double], aspect: Double) -> [View] {
        // Sums of everything above and to the left of each corner, so that any rectangle, also one that ends inside
        // a pixel, takes four lookups.
        let width = sampleWidth
        let height = sampleHeight
        var sums = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var row = 0.0
            for x in 0..<width {
                row += brightness[y * width + x]
                sums[(y + 1) * (width + 1) + x + 1] = sums[y * (width + 1) + x + 1] + row
            }
        }
        func corner(_ x: Double, _ y: Double) -> Double {
            let column = min(width - 1, Int(x))
            let line = min(height - 1, Int(y))
            let (across, down) = (x - Double(column), y - Double(line))
            func at(_ c: Int, _ l: Int) -> Double { sums[l * (width + 1) + c] }
            return (at(column, line) * (1 - across) + at(column + 1, line) * across) * (1 - down)
                + (at(column, line + 1) * (1 - across) + at(column + 1, line + 1) * across) * down
        }
        func view(keepX: Double, keepY: Double) -> View {
            let left = (1 - keepX) / 2 * Double(width)
            let top = (1 - keepY) / 2 * Double(height)
            let cellWidth = keepX * Double(width) / Double(gridSize)
            let cellHeight = keepY * Double(height) / Double(gridSize)
            var cells: [Double] = []
            cells.reserveCapacity(gridSize * gridSize)
            for row in 0..<gridSize {
                let (y0, y1) = (top + Double(row) * cellHeight, top + Double(row + 1) * cellHeight)
                for column in 0..<gridSize {
                    let (x0, x1) = (left + Double(column) * cellWidth, left + Double(column + 1) * cellWidth)
                    let sum = corner(x1, y1) - corner(x0, y1) - corner(x1, y0) + corner(x0, y0)
                    cells.append(sum / (cellWidth * cellHeight))
                }
            }
            let clear = clearCells(brightness: cells)
            return View(brighter: clear.brighter, darker: clear.darker, aspect: aspect * keepX / keepY)
        }
        var views = zooms.map { view(keepX: $0, keepY: $0) }
        if abs(aspect - 1) > 0.1 {
            views.append(aspect > 1 ? view(keepX: 1 / aspect, keepY: 1) : view(keepX: 1, keepY: aspect))
        }
        return views
    }
}

/// Looks made ready to be compared with each other in all the ways an edit can change them. Every look takes
/// `slots` grids in one flat list: as it is, its views, mirrored and turned both ways.
struct EditLooks {
    struct Grid {
        let brighter: PictureLook.Cells
        let darker: PictureLook.Cells
        let count: Int
        let aspect: Double

        init(_ brighter: PictureLook.Cells, _ darker: PictureLook.Cells, aspect: Double) {
            self.brighter = brighter
            self.darker = darker
            count = (brighter | darker).bitCount
            self.aspect = aspect
        }

        static let empty = Grid(.zero, .zero, aspect: 1)
    }

    /// 0: as it is, 1 to 4: views, 5: mirrored, 6 and 7: turned left and right.
    static let slots = 8
    private static let firstView = 1
    private static let mirrored = 5
    private static let left = 6
    private static let right = 7

    let grids: [Grid]

    init(_ looks: [PictureLook]) {
        var grids: [Grid] = []
        grids.reserveCapacity(looks.count * Self.slots)
        for look in looks {
            grids.append(Grid(look.brighter, look.darker, aspect: look.aspect))
            for index in 0..<4 {
                let view = index < look.views.count ? look.views[index] : nil
                grids.append(view.map { Grid($0.brighter, $0.darker, aspect: $0.aspect) } ?? .empty)
            }
            grids.append(Grid(look.brighter.mirrored, look.darker.mirrored, aspect: look.aspect))
            grids.append(Grid(look.brighter.turnedLeft, look.darker.turnedLeft, aspect: 1 / look.aspect))
            grids.append(Grid(look.brighter.turnedRight, look.darker.turnedRight, aspect: 1 / look.aspect))
        }
        self.grids = grids
    }

    /// How well the grids have to agree for a closer look, in percent. In the measurements it found 97 to 100 % of
    /// crops, mirrored, turned and recolored copies, and every closer look can decide in a few milliseconds.
    static let minAgreement = 65
    /// 6 %. A crop that keeps the shape keeps it only to whole pixels, and so does a view.
    static let maxAspectDifference = 0.06

    /// How the look at `second` may have been made from the one at `first`, or nil.
    func orientation(of second: Int, from first: Int) -> Orientation? {
        grids.withUnsafeBufferPointer { orientation(of: second, from: first, in: $0) }
    }

    @inline(__always)
    func orientation(of second: Int, from first: Int, in grids: UnsafeBufferPointer<Grid>) -> Orientation? {
        let mine = first * Self.slots
        let theirs = second * Self.slots
        let plain = grids[theirs]
        var best = 0
        var found: Orientation?
        @inline(__always) func consider(_ a: Grid, _ b: Grid, _ orientation: Orientation) {
            if let score = Self.agreement(a, b), score > best {
                best = score
                found = orientation
            }
        }
        consider(grids[mine], plain, .same)
        for slot in Self.firstView..<Self.mirrored {
            consider(grids[mine + slot], plain, .same)
            consider(grids[mine], grids[theirs + slot], .same)
        }
        consider(grids[mine + Self.mirrored], plain, .mirrored)
        consider(grids[mine + Self.left], plain, .turnedLeft)
        consider(grids[mine + Self.right], plain, .turnedRight)
        return found
    }

    /// The agreement scaled to compare without roots, or nil below `minAgreement` or for shapes too far apart.
    @inline(__always)
    private static func agreement(_ a: Grid, _ b: Grid) -> Int? {
        guard abs(a.aspect - b.aspect) <= maxAspectDifference * max(a.aspect, b.aspect) else { return nil }
        // Agreement can't exceed the smaller count measured against both, so many pairs stop here. Empty grids too.
        let (fewer, more) = a.count < b.count ? (a.count, b.count) : (b.count, a.count)
        guard fewer > 0, fewer * 10_000 >= minAgreement * minAgreement * more else { return nil }
        let same = ((a.brighter & b.brighter) | (a.darker & b.darker)).bitCount
        let opposite = ((a.brighter & b.darker) | (a.darker & b.brighter)).bitCount
        let score = same - opposite
        let product = a.count * b.count
        guard score > 0, score * score * 10_000 >= minAgreement * minAgreement * product else { return nil }
        return score * score * 10_000 / product
    }
}

extension CopyGrouping {
    /// Pairs of pictures that may be one photo edited, and aren't similar anyway. Plain pictures are left out.
    ///
    /// Every picture is compared with every other, on all cores. Returns nil when `isCancelled` says to stop.
    public static func possibleEdits(
        _ items: [(item: CopyCandidate, look: PictureLook)],
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [PossibleEdit]? {
        let looks = EditLooks(items.map(\.look))
        let isPlain = items.map(\.look.isPlain)
        let stripes = 64
        let found = Locked([PossibleEdit]())
        let stopped = Locked(false)
        DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
            looks.grids.withUnsafeBufferPointer { grids in
            var local: [PossibleEdit] = []
            var first = stripe
            while first < items.count {
                if isCancelled() {
                    stopped.change { $0 = true }
                    return
                }
                if !isPlain[first] {
                    var matcher: LookMatcher?
                    for second in (first + 1)..<items.count where !isPlain[second] {
                        guard let orientation = looks.orientation(of: second, from: first, in: grids) else { continue }
                        matcher = matcher ?? LookMatcher(items[first].look)
                        let apart = items[first].item.date.flatMap { date in items[second].item.date.map { abs(date - $0) } }
                        let isNear = apart.map { $0 <= PictureLook.nearInTime } ?? false
                        if !matcher!.isSimilar(items[second].look, isNearInTime: isNear) {
                            local.append(PossibleEdit(first: first, second: second, orientation: orientation))
                        }
                    }
                }
                first += stripes
            }
            found.change { $0 += local }
            }
        }
        if stopped.value { return nil }
        return found.value.sorted { ($0.first, $0.second) < ($1.first, $1.second) }
    }

    /// The possible edits a closer look confirms, on all cores. A pair without both closer looks is left out.
    /// Returns nil when `isCancelled` says to stop.
    public static func confirmedEdits(
        _ edits: [PossibleEdit], details: [Int: PictureDetail], aspects: [Int: Double],
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [PossibleEdit]? {
        let positions = Set(edits.flatMap { [$0.first, $0.second] })
        var pictures: [Int: AlignedPicture] = [:]
        for position in positions {
            if let detail = details[position], detail.isTelling {
                pictures[position] = AlignedPicture(detail)
            }
        }
        let prepared = pictures
        let verdicts = Locked([Bool](repeating: false, count: edits.count))
        let stopped = Locked(false)
        let stripes = min(64, max(1, edits.count))
        DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
            var index = stripe
            var confirmed: [Int] = []
            while index < edits.count {
                if isCancelled() {
                    stopped.change { $0 = true }
                    return
                }
                let edit = edits[index]
                if let first = prepared[edit.first], let second = prepared[edit.second],
                   let firstAspect = aspects[edit.first], let secondAspect = aspects[edit.second],
                   first.isEdited(into: second, orientation: edit.orientation, aspect: firstAspect, otherAspect: secondAspect) {
                    confirmed.append(index)
                }
                index += stripes
            }
            verdicts.change { verdicts in
                for index in confirmed {
                    verdicts[index] = true
                }
            }
        }
        if stopped.value { return nil }
        let verdict = verdicts.value
        return edits.indices.filter { verdict[$0] }.map { edits[$0] }
    }
}

/// A value several threads may change, one at a time.
final class Locked<Value>: @unchecked Sendable {
    private var stored: Value
    private let lock = NSLock()

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func change(_ body: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&stored)
    }
}

// MARK: Turning grids

extension SIMD4<UInt64> {
    /// Each row of 16 cells read from the other end.
    var mirrored: Self {
        var cells = self
        // Swap neighbors, then pairs, then fours, then bytes, inside every 16 bits.
        cells = ((cells & Self(repeating: 0x5555_5555_5555_5555)) &<< 1) | ((cells &>> 1) & Self(repeating: 0x5555_5555_5555_5555))
        cells = ((cells & Self(repeating: 0x3333_3333_3333_3333)) &<< 2) | ((cells &>> 2) & Self(repeating: 0x3333_3333_3333_3333))
        cells = ((cells & Self(repeating: 0x0F0F_0F0F_0F0F_0F0F)) &<< 4) | ((cells &>> 4) & Self(repeating: 0x0F0F_0F0F_0F0F_0F0F))
        cells = ((cells & Self(repeating: 0x00FF_00FF_00FF_00FF)) &<< 8) | ((cells &>> 8) & Self(repeating: 0x00FF_00FF_00FF_00FF))
        return cells
    }

    /// The grid turned a quarter to the left: the right column becomes the top row.
    var turnedLeft: Self { moving { row, column in (15 - column, row) } }

    /// The grid turned a quarter to the right: the left column becomes the top row.
    var turnedRight: Self { moving { row, column in (column, 15 - row) } }

    private func moving(_ place: (Int, Int) -> (Int, Int)) -> Self {
        var cells = Self.zero
        for index in 0..<256 where (self[index / 64] >> UInt64(index % 64)) & 1 == 1 {
            let (row, column) = place(index / 16, index % 16)
            let target = row * 16 + column
            cells[target / 64] |= UInt64(1) << UInt64(target % 64)
        }
        return cells
    }
}

// MARK: Lining up two closer looks

/// A closer look made ready to be lined up with another: its brightness at 128, 64, 32 and 16 cells a side.
struct AlignedPicture {
    struct Level {
        let side: Int
        let values: [Float]

        /// Half as many cells each way, each the average of four.
        func halved() -> Level {
            let half = side / 2
            var values = [Float](repeating: 0, count: half * half)
            for row in 0..<half {
                for column in 0..<half {
                    let first = 2 * row * side + 2 * column
                    values[row * half + column] = (self.values[first] + self.values[first + 1]
                        + self.values[first + side] + self.values[first + side + 1]) / 4
                }
            }
            return Level(side: half, values: values)
        }

        func turned(_ orientation: Orientation) -> Level {
            guard orientation != .same else { return self }
            var turned = values
            for row in 0..<side {
                for column in 0..<side {
                    let source = switch orientation {
                    case .same: row * side + column
                    case .mirrored: row * side + (side - 1 - column)
                    case .turnedLeft: column * side + (side - 1 - row)
                    case .turnedRight: (side - 1 - column) * side + row
                    }
                    turned[row * side + column] = values[source]
                }
            }
            return Level(side: side, values: turned)
        }

        /// The brightness at a place given in shares of the width and height, between the four nearest cells.
        @inline(__always)
        func value(atX x: Float, y: Float) -> Float {
            let fx = x * Float(side) - 0.5
            let fy = y * Float(side) - 0.5
            let column = Swift.max(0, Swift.min(side - 2, Int(fx.rounded(.down))))
            let row = Swift.max(0, Swift.min(side - 2, Int(fy.rounded(.down))))
            let across = Swift.max(0, Swift.min(1, fx - Float(column)))
            let down = Swift.max(0, Swift.min(1, fy - Float(row)))
            let first = row * side + column
            let top = values[first] * (1 - across) + values[first + 1] * across
            let bottom = values[first + side] * (1 - across) + values[first + side + 1] * across
            return top * (1 - down) + bottom * down
        }
    }

    /// Finest first.
    let levels: [Level]

    init(_ detail: PictureDetail) {
        var levels = [Level(side: PictureDetail.gridSize, values: detail.brightness.map(Float.init))]
        while levels.count < 4 {
            levels.append(levels[levels.count - 1].halved())
        }
        self.levels = levels
    }

    private init(levels: [Level]) {
        self.levels = levels
    }

    func turned(_ orientation: Orientation) -> AlignedPicture {
        AlignedPicture(levels: levels.map { $0.turned(orientation) })
    }

    /// How closely the whole pictures have to correlate once lined up. In the measurements, 95 % of crops and edits
    /// reached 0.96 or more.
    static let minCorrelation: Float = 0.95
    /// How closely their fine detail has to correlate: each picture less a blurred copy of itself. Two photos with one
    /// large shape on a plain ground, such as the moon and the sun, line up well, but their detail doesn't.
    static let minDetailCorrelation: Float = 0.8
    /// A crop keeps at least this share of the photo's width or height. Less would leave too little to compare.
    static let minShare: Float = 0.6

    /// Whether `other` is this picture, turned as given and maybe cropped, with its light or colors changed. Either
    /// one may be the crop of the other.
    func isEdited(into other: AlignedPicture, orientation: Orientation, aspect: Double, otherAspect: Double) -> Bool {
        let turned = self.turned(orientation)
        let turnedAspect = orientation == .turnedLeft || orientation == .turnedRight ? 1 / aspect : aspect
        for (large, small, largeAspect, smallAspect) in [
            (turned, other, turnedAspect, otherAspect), (other, turned, otherAspect, turnedAspect),
        ] {
            let found = large.bestCrop(of: small, ratio: Float(smallAspect / largeAspect))
            if found.correlation >= Self.minCorrelation && found.detail >= Self.minDetailCorrelation { return true }
        }
        return false
    }

    /// Where `small` best fits inside this picture, if it shows part of it. `ratio` is small's shape divided by this
    /// one's. Searches coarsely first and refines at finer levels.
    func bestCrop(of small: AlignedPicture, ratio: Float) -> (correlation: Float, detail: Float) {
        // Coarse: the small picture at 16 cells against this one at 32, every share and 9 x 9 places.
        var best = (score: Float(-1), left: Float(0), top: Float(0), share: Float(1))
        var share: Float = 1
        while share >= Self.minShare - 0.0001 {
            let width = share * ratio
            if width <= 1.04, width >= Self.minShare * 0.8 {
                let fitted = Swift.min(width, 1)
                for row in 0...8 {
                    for column in 0...8 {
                        let left = (1 - fitted) * Float(column) / 8
                        let top = (1 - share) * Float(row) / 8
                        let score = Self.correlation(levels[2], small.levels[3], left: left, top: top, width: fitted, height: share)
                        if score > best.score { best = (score, left, top, share) }
                    }
                }
            }
            share -= 0.025
        }
        // Hopeless places aren't refined. Coarse cells are smoother, so a true fit scores higher here, not lower.
        guard best.score >= 0.5 else { return (best.score, 0) }
        // Finer: nudge the place and the share while it gets better, at 64 then 128 cells.
        for (level, smallLevel, step) in [(1, 2, Float(0.01)), (0, 1, Float(0.004)), (0, 1, Float(0.0015))] {
            var score = Self.correlation(
                levels[level], small.levels[smallLevel], left: best.left, top: best.top,
                width: Swift.min(best.share * ratio, 1), height: best.share
            )
            var rounds = 0
            var improved = true
            while improved && rounds < 30 {
                improved = false
                rounds += 1
                for (dx, dy, ds) in [(step, 0, 0), (-step, 0, 0), (0, step, 0), (0, -step, 0), (0, 0, step), (0, 0, -step)] as [(Float, Float, Float)] {
                    let share = best.share + ds
                    let width = Swift.min(share * ratio, 1)
                    let (left, top) = (best.left + dx, best.top + dy)
                    guard share <= 1.0001, share > 0.3, left >= -0.01, top >= -0.01, left + width <= 1.01, top + share <= 1.01
                    else { continue }
                    let candidate = Self.correlation(levels[level], small.levels[smallLevel], left: left, top: top, width: width, height: share)
                    if candidate > score {
                        score = candidate
                        best = (candidate, left, top, share)
                        improved = true
                    }
                }
            }
            best.score = score
        }
        let width = Swift.min(best.share * ratio, 1)
        let detail = Self.detailCorrelation(levels[0], small.levels[1], left: best.left, top: best.top, width: width, height: best.share)
        return (best.score, detail)
    }

    /// The part of `large` that `small` covers, read at small's cells.
    private static func region(_ large: Level, _ small: Level, left: Float, top: Float, width: Float, height: Float) -> [Float] {
        let side = small.side
        var values = [Float](repeating: 0, count: side * side)
        for row in 0..<side {
            let y = top + height * (Float(row) + 0.5) / Float(side)
            for column in 0..<side {
                values[row * side + column] = large.value(atX: left + width * (Float(column) + 0.5) / Float(side), y: y)
            }
        }
        return values
    }

    /// Pearson's correlation of two lists of the same length: 1 when one is the other with more or less light or
    /// contrast.
    private static func correlation(_ a: [Float], _ b: [Float]) -> Float {
        var (sumA, sumB, sumAA, sumBB, sumAB): (Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0)
        for index in a.indices {
            let (x, y) = (a[index], b[index])
            sumA += x
            sumB += y
            sumAA += x * x
            sumBB += y * y
            sumAB += x * y
        }
        let count = Float(a.count)
        let covariance = sumAB - sumA * sumB / count
        let varianceA = sumAA - sumA * sumA / count
        let varianceB = sumBB - sumB * sumB / count
        guard varianceA > 0.001, varianceB > 0.001 else { return 0 }
        return covariance / (varianceA * varianceB).squareRoot()
    }

    private static func correlation(_ large: Level, _ small: Level, left: Float, top: Float, width: Float, height: Float) -> Float {
        correlation(region(large, small, left: left, top: top, width: width, height: height), small.values)
    }

    /// The correlation of what is left of both after taking away a blurred copy of each.
    private static func detailCorrelation(_ large: Level, _ small: Level, left: Float, top: Float, width: Float, height: Float) -> Float {
        let side = small.side
        func fine(_ values: [Float]) -> [Float] {
            var blurred = values
            for _ in 0..<2 {
                var next = blurred
                for row in 0..<side {
                    for column in 0..<side {
                        var sum: Float = 0
                        var count: Float = 0
                        for y in Swift.max(0, row - 1)...Swift.min(side - 1, row + 1) {
                            for x in Swift.max(0, column - 1)...Swift.min(side - 1, column + 1) {
                                sum += blurred[y * side + x]
                                count += 1
                            }
                        }
                        next[row * side + column] = sum / count
                    }
                }
                blurred = next
            }
            return zip(values, blurred).map { $0 - $1 }
        }
        let a = fine(region(large, small, left: left, top: top, width: width, height: height))
        let b = fine(small.values)
        var (sumAB, sumAA, sumBB): (Float, Float, Float) = (0, 0, 0)
        for index in a.indices {
            sumAB += a[index] * b[index]
            sumAA += a[index] * a[index]
            sumBB += b[index] * b[index]
        }
        guard sumAA > 0.001, sumBB > 0.001 else { return 0 }
        return sumAB / (sumAA * sumBB).squareRoot()
    }
}
