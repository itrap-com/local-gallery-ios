/// What deleting a copy would lose besides the picture itself. A higher value matters more.
public struct CopyWorth: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The moving part of a Live Photo.
    public static let motion = CopyWorth(rawValue: 1)
    /// A place in one of the owner's albums or collections.
    public static let inAlbum = CopyWorth(rawValue: 2)
    public static let favorite = CopyWorth(rawValue: 4)
}

/// One visible photo or video, reduced to what the duplicate review needs. It holds no name, place
/// or album.
public struct CopyCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    /// When it was taken, else when it last changed, in seconds since 1970. nil when neither is known.
    public let date: Double?
    /// The item's change stamp when it was scanned, or 0 when unknown. Another stamp later means the
    /// scan no longer describes the item.
    public let stamp: Double
    public let pixelCount: Int
    public let worth: CopyWorth
    /// The item's size on this iPhone, or nil when it isn't known.
    public internal(set) var byteCount: Int64?

    public init(
        id: String,
        date: Double? = nil,
        stamp: Double = 0,
        pixelCount: Int = 0,
        worth: CopyWorth = [],
        byteCount: Int64? = nil
    ) {
        self.id = id
        self.date = date
        self.stamp = stamp
        self.pixelCount = pixelCount
        self.worth = worth
        self.byteCount = byteCount
    }

    /// The order in which copies deserve to stay: the one that carries the most, then the most
    /// pixels, then the oldest, as on Android. The identifier settles ties, so a scan always suggests
    /// the same copy.
    func isBetterToKeep(than other: CopyCandidate) -> Bool {
        if worth != other.worth { return worth.rawValue > other.worth.rawValue }
        if pixelCount != other.pixelCount { return pixelCount > other.pixelCount }
        let mine = date ?? .infinity
        let theirs = other.date ?? .infinity
        if mine != theirs { return mine < theirs }
        return id < other.id
    }
}

/// Two or more copies of one picture or video, and the one that stays.
public struct CopyGroup: Equatable, Sendable, Identifiable {
    /// The copy the scan suggested keeping. It stays the group's identity when the owner picks another.
    public let id: String
    /// Every copy, in the order they deserve to stay.
    public internal(set) var copies: [CopyCandidate]
    public internal(set) var keptID: String

    /// Returns nil for fewer than two copies: there is nothing to review.
    init?(_ members: [CopyCandidate]) {
        let ranked = members.sorted { $0.isBetterToKeep(than: $1) }
        guard ranked.count >= 2, let best = ranked.first else { return nil }
        id = best.id
        copies = ranked
        keptID = best.id
    }

    /// Every copy except the kept one.
    public var others: [CopyCandidate] { copies.filter { $0.id != keptID } }

    /// What deleting all the other copies would free, counting only known sizes.
    var reclaimableBytes: Int64 { others.reduce(0) { $0 + ($1.byteCount ?? 0) } }
}

/// Turns scanned items into groups of copies. The groups that would free the most come first, then
/// the ones with the most copies, then the newest.
public enum CopyGrouping {
    /// Groups items with the same content fingerprint. Items without one are left out.
    public static func exact(_ items: [CopyCandidate], fingerprint: (CopyCandidate) -> String?) -> [CopyGroup] {
        var buckets: [String: [CopyCandidate]] = [:]
        for item in items {
            if let key = fingerprint(item) {
                buckets[key, default: []].append(item)
            }
        }
        return sorted(buckets.values.compactMap(CopyGroup.init))
    }

    /// Groups pictures that look alike.
    ///
    /// Every member of a group is similar to the copy the scan suggests keeping. Similarity doesn't
    /// carry over (A like B and B like C doesn't make A like C), so chaining neighbours together, as
    /// Android does, can offer to delete a picture that looks nothing like the one that stays.
    ///
    /// Compares every pair: 5 to 20 seconds for 50,000 pictures on a desktop computer, depending on
    /// how alike they are. Returns nil when `isCancelled` says to stop.
    public static func similar(
        _ items: [(item: CopyCandidate, look: PictureLook)],
        isCancelled: () -> Bool = { false }
    ) -> [CopyGroup]? {
        let ranked = items.sorted { $0.item.isBetterToKeep(than: $1.item) }
        let looks = ranked.map(\.look)
        var isTaken = [Bool](repeating: false, count: ranked.count)
        var groups: [CopyGroup] = []
        for leader in ranked.indices where !isTaken[leader] {
            if isCancelled() { return nil }
            let matcher = LookMatcher(looks[leader])
            var members = [ranked[leader].item]
            for other in (leader + 1)..<ranked.count where !isTaken[other] && matcher.matches(looks[other]) {
                isTaken[other] = true
                members.append(ranked[other].item)
            }
            if let group = CopyGroup(members) {
                groups.append(group)
            }
        }
        return sorted(groups)
    }

    private static func sorted(_ groups: [CopyGroup]) -> [CopyGroup] {
        groups.sorted { a, b in
            let sizes = (a.reclaimableBytes, b.reclaimableBytes)
            if sizes.0 != sizes.1 { return sizes.0 > sizes.1 }
            if a.copies.count != b.copies.count { return a.copies.count > b.copies.count }
            let dates = (a.copies.first?.date ?? -.infinity, b.copies.first?.date ?? -.infinity)
            if dates.0 != dates.1 { return dates.0 > dates.1 }
            return a.id < b.id
        }
    }
}
