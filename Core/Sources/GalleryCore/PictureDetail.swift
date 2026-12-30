/// A closer view of a picture than `PictureLook`: 128 x 128 brightness values and 16 x 16 colors.
///
/// It tells a picture that was saved again, smaller or compressed harder, from another shot of the
/// same scene. A copy differs by a few levels of brightness at most. In another shot the camera or
/// something in front of it has moved, so some cells differ by far more. `docs/adr/IOS-0001` has the
/// measurements.
///
/// It is made for likely copies only and never stored.
public struct PictureDetail: Sendable {
    /// The drawing a detail is read from is square, whatever the shape of the picture.
    public static let sampleSide = 256
    static let gridSize = 128
    static let colorGridSize = 16

    /// How far apart the brightness of one cell may be, out of 255. Copies from messengers stay
    /// within 5. One other digit in a screenshot makes a difference of at least 24.
    static let maxCellDifference = 12
    /// The same for the red, green or blue of one color cell, because a black-and-white version of a
    /// photo isn't a copy of it.
    static let maxColorDifference = 8
    /// How much two neighboring cells have to differ somewhere in the picture. In a plainer one, such
    /// as a photo of the night sky, a second shot would look the same.
    static let minStep = 4 * maxCellDifference

    /// Row by row from the top.
    let brightness: [UInt8]
    /// Red, green and blue of every color cell, row by row from the top.
    let colors: [UInt8]
    /// Whether the picture shows enough to recognize a copy of it.
    let isTelling: Bool

    init(brightness: [UInt8], colors: [UInt8], isTelling: Bool) {
        self.brightness = brightness
        self.colors = colors
        self.isTelling = isTelling
    }

    /// Reads a picture of any size from its RGBA bytes, row by row from the top. Returns nil when there are
    /// more or fewer than the size needs.
    public init?(rgba: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        let turned = rgba.withUnsafeBufferPointer { rgba in
            Self.squeezedAndTurned(width: width, height: height) { pixel in
                SIMD4(Float(rgba[4 * pixel]), Float(rgba[4 * pixel + 1]), Float(rgba[4 * pixel + 2]), 255)
            }
        }
        var drawing: [UInt8] = []
        drawing.reserveCapacity(Self.sampleSide * Self.sampleSide * 4)
        for pixel in Self.squeezedAndTurned(width: height, height: Self.sampleSide, pixel: { turned[$0] }) {
            for channel in 0..<4 {
                drawing.append(UInt8(pixel[channel] + 0.5))
            }
        }
        self.init(drawing: drawing)
    }

    /// Makes every row of a picture `sampleSide` pixels long and turns the rows into columns, so doing it
    /// twice squeezes the picture in both directions.
    ///
    /// A pixel of the drawing is an average of those around its place, and the farther away one is, the less
    /// it counts. Cruder ways leave pixels out or count some twice, different ones at every size. That moves
    /// sharp edges, and a smaller copy then looks like another shot. Apple doesn't say how iOS makes
    /// pictures smaller, so Gallery doesn't leave this step to iOS.
    private static func squeezedAndTurned(
        width: Int, height: Int, pixel: (Int) -> SIMD4<Float>
    ) -> [SIMD4<Float>] {
        let step = Float(width) / Float(sampleSide)
        let reach = max(step, 1)
        let shares = (0..<sampleSide).map { column in
            let center = (Float(column) + 0.5) * step
            let first = max(0, Int((center - reach).rounded()))
            let end = min(width, Int((center + reach).rounded()))
            let weights = (first..<end).map { max(0, 1 - abs(Float($0) + 0.5 - center) / reach) }
            let total = weights.reduce(0, +)
            return (first: first, weights: weights.map { $0 / total })
        }
        var result = [SIMD4<Float>](repeating: .zero, count: sampleSide * height)
        var line = [SIMD4<Float>](repeating: .zero, count: width)
        for row in 0..<height {
            for x in 0..<width {
                line[x] = pixel(row * width + x)
            }
            for (column, share) in shares.enumerated() {
                var average = SIMD4<Float>.zero
                for (offset, weight) in share.weights.enumerated() {
                    average += weight * line[share.first + offset]
                }
                result[column * height + row] = average
            }
        }
        return result
    }

    /// Reads the drawing. Returns nil when it has another size.
    init?(drawing rgba: [UInt8]) {
        let side = Self.sampleSide
        guard rgba.count == side * side * 4 else { return nil }
        let cell = side / Self.gridSize
        let colorCell = side / Self.colorGridSize
        var light = [Int](repeating: 0, count: Self.gridSize * Self.gridSize)
        var color = [Int](repeating: 0, count: Self.colorGridSize * Self.colorGridSize * 3)
        rgba.withUnsafeBufferPointer { rgba in
            for y in 0..<side {
                for x in 0..<side {
                    let offset = (y * side + x) * 4
                    let red = Int(rgba[offset])
                    let green = Int(rgba[offset + 1])
                    let blue = Int(rgba[offset + 2])
                    light[y / cell * Self.gridSize + x / cell] += 299 * red + 587 * green + 114 * blue
                    let first = (y / colorCell * Self.colorGridSize + x / colorCell) * 3
                    color[first] += red
                    color[first + 1] += green
                    color[first + 2] += blue
                }
            }
        }
        brightness = light.map { UInt8($0 / (1000 * cell * cell)) }
        colors = color.map { UInt8($0 / (colorCell * colorCell)) }
        isTelling = Self.hasClearStep(brightness)
    }

    /// Whether both show the very same picture, so that only size, compression or the file differ.
    /// False when either is too plain to tell.
    ///
    /// `coarsely` compares the brightness in cells twice as large, 64 x 64. That suits a copy too small to
    /// fill the drawing sharply: iOS blurs its edges in a way of its own, and in the measurements one copy
    /// in seven of a 320-pixel version was missed at the full size. Another shot of the same scene is as
    /// large as the first, so it is always compared at the full size.
    public func showsSamePicture(as other: PictureDetail, coarsely: Bool = false) -> Bool {
        guard isTelling, other.isTelling, Self.isClose(colors, other.colors, limit: Self.maxColorDifference) else {
            return false
        }
        guard coarsely else { return Self.isClose(brightness, other.brightness, limit: Self.maxCellDifference) }
        return Self.isClose(Self.halved(brightness), Self.halved(other.brightness), limit: Self.maxCellDifference)
    }

    /// The brightness in cells twice as wide and twice as high, rounded.
    /// Whether two frames from the middle of videos are the same frame. Unlike a photo, a frame may be
    /// plain, such as a dark one between scenes; then it has to be the same plain picture.
    func showsSameFrame(as other: PictureDetail, coarsely: Bool = false) -> Bool {
        guard isTelling == other.isTelling else { return false }
        if isTelling { return showsSamePicture(as: other, coarsely: coarsely) }
        return Self.isClose(colors, other.colors, limit: Self.maxColorDifference)
            && Self.isClose(Self.halved(brightness), Self.halved(other.brightness), limit: Self.maxCellDifference)
    }

    static func halved(_ cells: [UInt8]) -> [UInt8] {
        let side = gridSize / 2
        var halved = [UInt8](repeating: 0, count: side * side)
        for row in 0..<side {
            for column in 0..<side {
                let first = 2 * row * gridSize + 2 * column
                let sum = Int(cells[first]) + Int(cells[first + 1]) + Int(cells[first + gridSize])
                    + Int(cells[first + gridSize + 1])
                halved[row * side + column] = UInt8((sum + 2) / 4)
            }
        }
        return halved
    }

    /// Compares 64 values at a time and stops at the first that are too far apart. Between two shots of one
    /// view often only a small spot has changed. Jumping through the picture finds it much sooner than going
    /// row by row, and 79 shares no factor with the number of portions, so it reaches each of them.
    ///
    /// Operators that don't check for overflow let the processor compare many values at once. Nothing here
    /// can overflow.
    private static func isClose(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Bool {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                let portions = a.count / 64
                for step in 0..<portions {
                    let first = step &* 79 % portions &* 64
                    var apart: UInt8 = 0
                    for offset in 0..<64 {
                        let here = a[first &+ offset]
                        let there = b[first &+ offset]
                        apart = max(apart, max(here, there) &- min(here, there))
                    }
                    if apart > limit { return false }
                }
                return true
            }
        }
    }

    private static func hasClearStep(_ cells: [UInt8]) -> Bool {
        cells.indices.contains { index in
            let here = Int(cells[index])
            let right = index % gridSize + 1 < gridSize ? Int(cells[index + 1]) : here
            let below = index + gridSize < cells.count ? Int(cells[index + gridSize]) : here
            return abs(here - right) >= minStep || abs(here - below) >= minStep
        }
    }
}
