/// The order a slideshow plays its list in, and the slide showing now. Same rules as on Android.
public struct SlideshowOrder: Equatable, Sendable {
    public let count: Int
    /// Positions in the list, in playing order. nil while the list plays as it is.
    private var shuffled: [Int]?
    /// The current slide's place in the playing order.
    private var place: Int

    /// Starts at a position in the list. One outside the list becomes the nearest inside it.
    public init(count: Int, start: Int = 0) {
        self.count = max(count, 0)
        place = min(max(start, 0), max(count - 1, 0))
    }

    /// The current slide's position in the list.
    public var current: Int { shuffled?[place] ?? place }

    public var isShuffled: Bool { shuffled != nil }

    /// Shuffles the rest of the list behind the current slide, or goes back to the list's own order.
    /// The current slide stays on screen either way.
    public mutating func setShuffled(_ isOn: Bool, using generator: inout some RandomNumberGenerator) {
        guard isOn != isShuffled, count > 0 else { return }
        let slide = current
        if isOn {
            shuffled = [slide] + (0..<count).filter { $0 != slide }.shuffled(using: &generator)
            place = 0
        } else {
            shuffled = nil
            place = slide
        }
    }

    public mutating func setShuffled(_ isOn: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(isOn, using: &generator)
    }

    /// Goes to the next slide, or from the last one back to the first when looping. Returns false,
    /// and stays, when the slideshow is over.
    public mutating func advance(loops: Bool) -> Bool {
        if place + 1 < count {
            place += 1
        } else if loops, count > 0 {
            place = 0
        } else {
            return false
        }
        return true
    }

    /// Goes to the slide before, or from the first one to the last when looping.
    public mutating func goBack(loops: Bool) {
        if place > 0 {
            place -= 1
        } else if loops, count > 0 {
            place = count - 1
        }
    }
}
