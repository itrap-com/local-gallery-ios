/// What a cleanup looks for.
public enum CleanupKind: Sendable {
    /// One photo or video saved more than once: the same files, or the same picture in another size
    /// or file.
    case duplicates
    /// Different photos that look alike, and different videos.
    case similar
}

/// What deleting a copy would lose besides the picture itself.
public struct CopyWorth: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The moving part of a Live Photo or an animated picture.
    public static let motion = CopyWorth(rawValue: 1)
    /// A place in one of the owner's albums or collections.
    public static let inAlbum = CopyWorth(rawValue: 2)
    public static let favorite = CopyWorth(rawValue: 4)
    /// A note of where it was taken.
    public static let location = CopyWorth(rawValue: 8)
    /// Edits, with the original under them.
    public static let edits = CopyWorth(rawValue: 16)
    /// The depth of a Portrait photo.
    public static let depth = CopyWorth(rawValue: 32)
    public static let raw = CopyWorth(rawValue: 64)

    /// What more pixels don't make up for.
    static let beyondPixels: CopyWorth = [.motion, .edits, .depth, .raw]
}

/// One visible photo or video, reduced to what the duplicate review needs. It says whether there is
/// an album or a location, but not which.
public struct CopyCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    public let isVideo: Bool
    /// When it was taken, in seconds since 1970, or nil when that isn't known. A copy that was saved
    /// from a message usually has the time it was saved.
    public let date: Double?
    /// The item's change stamp when it was scanned, or 0 when unknown. Another stamp later means the
    /// scan no longer describes the item.
    public internal(set) var stamp: Double
    /// 0 when unknown.
    public let pixelCount: Int
    public var worth: CopyWorth
    /// A hash of all its files, or nil when they weren't read.
    public var content: String?
    /// The item's size on this iPhone, or nil when it isn't known.
    public var byteCount: Int64?

    public init(
        id: String,
        isVideo: Bool = false,
        date: Double? = nil,
        stamp: Double = 0,
        pixelCount: Int = 0,
        worth: CopyWorth = [],
        content: String? = nil,
        byteCount: Int64? = nil
    ) {
        self.id = id
        self.isVideo = isVideo
        self.date = date
        self.stamp = stamp
        self.pixelCount = pixelCount
        self.worth = worth
        self.content = content
        self.byteCount = byteCount
    }

    /// The order in which copies deserve to stay. The identifier settles ties, so a scan always
    /// suggests the same copy.
    func isBetterToKeep(than other: CopyCandidate, for kind: CleanupKind) -> Bool {
        let mine = merits(for: kind)
        let theirs = other.merits(for: kind)
        return mine == theirs ? id < other.id : theirs.lexicographicallyPrecedes(mine)
    }

    /// What speaks for keeping this copy, the most important first.
    private func merits(for kind: CleanupKind) -> [Double] {
        func has(_ part: CopyWorth) -> Double { worth.contains(part) ? 1 : 0 }
        let pixels = Double(pixelCount)
        let age = -(date ?? .infinity)
        return switch kind {
        // One picture: first its quality, then what is known about the moment it was taken. Albums and
        // favorites say little, because the copy that stays takes them over. Of two equal ones, the
        // larger file is usually the less compressed.
        case .duplicates:
            [
                pixels, has(.motion), has(.location), (age / 60).rounded(.down),
                has(.favorite), has(.inAlbum), Double(byteCount ?? 0), age,
            ]
        // Different pictures: the owner may have chosen one already.
        case .similar:
            [has(.favorite), pixels, has(.motion), has(.inAlbum), has(.location), age]
        }
    }

    /// How a copy of a picture compares with the one that stays.
    public enum Relation: Sendable {
        /// All of their files are the same.
        case identical
        case smaller
        /// As many pixels, or nobody knows how many, but another file or one that wasn't read.
        case sameSize
        case larger
    }

    public func relation(to kept: CopyCandidate) -> Relation {
        if let content, content == kept.content { return .identical }
        if pixelCount == kept.pixelCount || pixelCount == 0 || kept.pixelCount == 0 { return .sameSize }
        return pixelCount < kept.pixelCount ? .smaller : .larger
    }

    /// Whether this copy was taken before the other one. Saving a photo again can drop fractions of a
    /// second, so less than a minute doesn't count. A date the other one lacks does.
    public func isOlder(than other: CopyCandidate) -> Bool {
        guard let date else { return false }
        return date < (other.date ?? .infinity) - 60
    }

    /// Whether the copy that stays has all this one has: the same files, or the same photo with more
    /// pixels.
    ///
    /// - An older copy isn't covered. It has the date the picture was taken, or is even the original
    ///   that a larger one was made from. Dates and places count for identical files too, because
    ///   Photos can change both without touching the file.
    /// - Something that moves has to be identical, because only a still of it was compared. So does one
    ///   with edits, depth or a RAW file, which a larger picture doesn't replace.
    func isCovered(by kept: CopyCandidate) -> Bool {
        guard !isOlder(than: kept), !worth.contains(.location) || kept.worth.contains(.location) else { return false }
        return switch relation(to: kept) {
        case .identical: true
        case .smaller: !isVideo && worth.isDisjoint(with: .beyondPixels)
        case .sameSize, .larger: false
        }
    }
}

/// A video that may be another one with its end cut off.
public struct PossibleTrim: Sendable, Equatable {
    /// Positions in the list that was searched.
    public let shorter: Int
    public let longer: Int
    /// Where both are read, in seconds: a quarter, half and three quarters of the shorter one's length.
    public let times: [Double]
}

/// Two or more copies of one picture or video, and the one that stays.
public struct CopyGroup: Equatable, Sendable, Identifiable {
    /// The copy the scan suggested keeping. It stays the group's identity when the owner picks another.
    public let id: String
    /// Every copy, in the order they deserve to stay.
    public internal(set) var copies: [CopyCandidate]
    public internal(set) var keptID: String
    /// Similar photos that joined the group as an edited version of another, and how they were turned.
    public internal(set) var edits: [String: Orientation] = [:]
    /// The clearly sharpest of the photos that could stay, when that is known.
    public internal(set) var sharpestID: String?
    /// Photos clearly less sharp than the sharpest.
    public internal(set) var lessSharpIDs: Set<String> = []

    /// Returns nil for fewer than two copies: there is nothing to review.
    init?(_ members: [CopyCandidate], kind: CleanupKind) {
        let ranked = members.sorted { $0.isBetterToKeep(than: $1, for: kind) }
        guard ranked.count >= 2, let best = ranked.first else { return nil }
        id = best.id
        copies = ranked
        keptID = best.id
    }

    public var kept: CopyCandidate? { copies.first { $0.id == keptID } }

    /// Every copy except the kept one.
    public var others: [CopyCandidate] { copies.filter { $0.id != keptID } }

    /// What deleting all the other copies would free, counting only known sizes.
    var reclaimableBytes: Int64 { others.reduce(0) { $0 + ($1.byteCount ?? 0) } }

    /// Fills in sizes that were read after grouping.
    public mutating func setSizes(_ sizes: [String: Int64]) {
        for index in copies.indices {
            if let bytes = sizes[copies[index].id] {
                copies[index].byteCount = bytes
            }
        }
    }
}

/// A likely copy after a closer look.
public struct LikelyCopy: Sendable {
    let item: CopyCandidate
    /// nil when this iPhone has no preview that is large enough.
    let detail: PictureDetail?
    /// How long a video is, in seconds.
    let duration: Double
    /// Closer looks of a video at `frameShares` of its length, or none when they couldn't be read.
    let frames: [PictureDetail]

    public init(item: CopyCandidate, detail: PictureDetail? = nil, duration: Double = 0, frames: [PictureDetail] = []) {
        self.item = item
        self.detail = detail
        self.duration = duration
        self.frames = frames
    }

    /// Where in a video its frames are compared: a quarter, half and three quarters of the way.
    public static let frameShares = [0.25, 0.5, 0.75]

    /// The times, in seconds, at which to read the frames of videos with these lengths. Copies differ in
    /// length by a few frames, so each video's times come from the shortest length among those it may be
    /// a copy of. Otherwise the frames of a long video would be read up to a fifth of a second apart.
    public static func frameTimes(durations: [Double]) -> [[Double]] {
        let sorted = durations.sorted()
        return durations.map { duration in
            let shortest = sorted.first { $0 >= duration - maxDurationDifference } ?? duration
            return frameShares.map { $0 * shortest }
        }
    }

    /// Re-saving can change a video's length by a few frames.
    static let maxDurationDifference = 0.25
    /// Below this many pixels a copy can't fill the closer look's drawing sharply, so it is compared in
    /// larger cells. A 640 x 480 copy has 307,200 and is still compared at the full size.
    static let maxBlurredPixels = 300_000
    /// Below this many pixels a video is compared in rough cells. Real copies of 176 or 128 pixels wide were
    /// found 0 of 24 times in coarse cells, and 24 and 22 of 24 in rough ones. Photos aren't: a video needs
    /// its first frame, its length and three more frames to agree as well, while a photo has only itself.
    static let maxRoughVideoPixels = 50_000

    /// Whether both are the same photo or video: the same files, or the same picture in another file.
    ///
    /// A video is compared by its first frame and its length, and by three frames from its middle when
    /// both could be read. Then a video in another file of the same size counts too, such as one exported
    /// again. Without them, a camera that always films the same spot makes many videos that start and last
    /// the same, all in one size; so a video in another file counts only when its size is another one too.
    func isCopy(of other: LikelyCopy) -> Bool {
        guard item.isVideo == other.item.isVideo else { return false }
        let relation = item.relation(to: other.item)
        if relation == .identical { return true }
        let fewest = min(item.pixelCount, other.item.pixelCount)
        let cells: PictureDetail.Cells = if fewest <= 0 || fewest >= Self.maxBlurredPixels {
            .fine
        } else if item.isVideo, fewest < Self.maxRoughVideoPixels {
            .rough
        } else {
            .coarse
        }
        guard let detail, let theirs = other.detail, detail.showsSamePicture(as: theirs, in: cells) else {
            return false
        }
        guard item.isVideo else { return true }
        guard abs(duration - other.duration) <= Self.maxDurationDifference else { return false }
        let count = Self.frameShares.count
        guard frames.count == count, other.frames.count == count else { return relation != .sameSize }
        // Frames are compared in larger cells: a video compressed again loses more of its fine detail than a
        // photo does, and three frames together with the first and the length rarely all agree by chance.
        return zip(frames, other.frames).allSatisfy { $0.showsSameFrame(as: $1, in: cells == .rough ? .rough : .coarse) }
    }
}

/// Turns scanned items into groups of copies.
public enum CopyGrouping {
    /// The pictures that may be copies of each other, as positions in `looks`. A closer look has to
    /// decide, because a cluster can also hold two that only resemble a third one.
    ///
    /// Plain pictures are left out: any two of one color look the same. Returns nil when `isCancelled`
    /// says to stop.
    public static func likelyCopies(_ looks: [PictureLook], isCancelled: () -> Bool = { false }) -> [[Int]]? {
        let colors = ColorIndex(looks)
        var isTaken = [Bool](repeating: false, count: looks.count)
        var clusters: [[Int]] = []
        for first in looks.indices where !isTaken[first] {
            if isCancelled() { return nil }
            isTaken[first] = true
            var cluster = [first]
            var next = 0
            while next < cluster.count {
                let look = looks[cluster[next]]
                next += 1
                let matcher = LookMatcher(look)
                for other in colors.near(look, within: PictureDetail.maxColorDifference)
                where !isTaken[other] && matcher.mayBeCopy(looks[other]) {
                    isTaken[other] = true
                    cluster.append(other)
                }
            }
            if cluster.count > 1 {
                clusters.append(cluster)
            }
        }
        return clusters
    }

    /// Sorts a cluster of likely copies into groups. Every member of a group is a copy of every other
    /// one, so whichever the owner keeps, the rest are copies of it.
    ///
    /// Thousands of shots of one view take a while. Returns nil when `isCancelled` says to stop.
    public static func duplicates(
        _ cluster: [LikelyCopy], isCancelled: () -> Bool = { false }
    ) -> [CopyGroup]? {
        var groups: [[LikelyCopy]] = []
        // Nothing can be said about a copy whose files weren't read and that shows too little. There may be
        // thousands of them, so they aren't even compared.
        let known = cluster.filter { $0.item.content != nil || $0.detail?.isTelling == true }
        for copy in known.sorted(by: { $0.item.isBetterToKeep(than: $1.item, for: .duplicates) }) {
            if isCancelled() { return nil }
            if let index = groups.firstIndex(where: { $0.allSatisfy(copy.isCopy) }) {
                groups[index].append(copy)
            } else {
                groups.append([copy])
            }
        }
        return groups.compactMap { CopyGroup($0.map(\.item), kind: .duplicates) }
    }

    /// Fills in the sizes that were read for groups of copies, and puts the groups in order. The size
    /// can decide which of two equal copies stays.
    public static func measured(_ groups: [CopyGroup], sizes: [String: Int64]) -> [CopyGroup] {
        sorted(groups.compactMap { group in
            var group = group
            group.setSizes(sizes)
            return CopyGroup(group.copies, kind: .duplicates)
        })
    }

    /// Groups pictures that look alike.
    ///
    /// Every member of a group is similar to the copy the scan suggests keeping. Similarity doesn't
    /// carry over (A like B and B like C doesn't make A like C), so chaining neighbours together, as
    /// Android does, can offer to delete a picture that looks nothing like the one that stays.
    ///
    /// `edits` are pairs of positions in `items` that a closer look found to be one photo edited, from
    /// `confirmedEdits`. They count as similar too, whenever they were taken.
    ///
    /// `middles` are looks of the middle of videos, one for each item. Then a video is similar only when
    /// its middle is similar too, so two clips that only start alike stay apart.
    ///
    /// `trims` are pairs of videos that `isTrim` found to be one video with its end cut off. They count as
    /// similar although their middles differ.
    ///
    /// Returns nil when `isCancelled` says to stop.
    public static func similar(
        _ items: [(item: CopyCandidate, look: PictureLook)],
        edits: [PossibleEdit] = [],
        trims: [PossibleTrim] = [],
        middles: [PictureLook]? = nil,
        isCancelled: () -> Bool = { false }
    ) -> [CopyGroup]? {
        precondition(middles == nil || middles?.count == items.count, "one middle for each video")
        let edits = edits + trims.map { PossibleEdit(first: $0.longer, second: $0.shorter, orientation: .same) }
        let order = items.indices.sorted { items[$0].item.isBetterToKeep(than: items[$1].item, for: .similar) }
        let ranked = order.map { items[$0] }
        var rankOf = [Int](repeating: 0, count: items.count)
        for (rank, position) in order.enumerated() {
            rankOf[position] = rank
        }
        var edited: [Int: [(other: Int, orientation: Orientation)]] = [:]
        for edit in edits {
            edited[rankOf[edit.first], default: []].append((rankOf[edit.second], edit.orientation))
            edited[rankOf[edit.second], default: []].append((rankOf[edit.first], edit.orientation.undone))
        }
        let looks = ranked.map(\.look)
        let rankedMiddles = middles.map { middles in order.map { middles[$0] } }
        let colors = ColorIndex(looks)
        let times = TimeIndex(ranked.map(\.item.date))
        var isTaken = [Bool](repeating: false, count: ranked.count)
        var groups: [CopyGroup] = []
        for leader in ranked.indices where !isTaken[leader] {
            if isCancelled() { return nil }
            isTaken[leader] = true
            let matcher = LookMatcher(looks[leader])
            let middleMatcher = rankedMiddles.map { LookMatcher($0[leader]) }
            var members = [ranked[leader].item]
            var joinedAsEdits: [String: Orientation] = [:]
            func add(_ other: Int, isNearInTime: Bool) {
                guard !isTaken[other], matcher.isSimilar(looks[other], isNearInTime: isNearInTime) else { return }
                if let middleMatcher, let rankedMiddles,
                   !middleMatcher.isSimilar(rankedMiddles[other], isNearInTime: isNearInTime) {
                    return
                }
                isTaken[other] = true
                members.append(ranked[other].item)
            }
            for (other, orientation) in edited[leader] ?? [] where !isTaken[other] {
                isTaken[other] = true
                members.append(ranked[other].item)
                joinedAsEdits[ranked[other].item.id] = orientation
            }
            for other in times.near(ranked[leader].item.date, within: PictureLook.nearInTime) {
                add(other, isNearInTime: true)
            }
            for other in colors.near(looks[leader], within: PictureLook.maxColorDistance) {
                add(other, isNearInTime: false)
            }
            if var group = CopyGroup(members, kind: .similar) {
                group.edits = joinedAsEdits
                groups.append(group)
            }
        }
        return sorted(groups)
    }

    /// The most videos that start alike among which shortened copies are looked for. Each shorter one
    /// costs three frames of every longer one, so a camera that films one spot all day would take too long.
    static let maxTrimmedCluster = 12

    /// Pairs of videos that may be one video with its end cut off, as when a clip is saved again after
    /// trimming it: they start alike, differ in length by more than a few frames, and aren't in one
    /// group yet. Only its end: a video cut at its start starts with another frame and isn't found.
    ///
    /// `starts` are groups of positions of videos that start alike, `durations` their lengths in seconds,
    /// and `together` the groups they are in already.
    public static func possibleTrims(_ starts: [[Int]], durations: [Double], together: [[Int]]) -> [PossibleTrim] {
        var groupOf: [Int: Int] = [:]
        for (index, group) in together.enumerated() {
            for position in group { groupOf[position] = index }
        }
        var trims: [PossibleTrim] = []
        for cluster in starts where cluster.count <= maxTrimmedCluster {
            for shorter in cluster {
                for longer in cluster where durations[longer] - durations[shorter] > LikelyCopy.maxDurationDifference {
                    guard durations[shorter] > 0 else { continue }
                    if let group = groupOf[shorter], groupOf[longer] == group { continue }
                    trims.append(PossibleTrim(
                        shorter: shorter, longer: longer, times: LikelyCopy.frameShares.map { $0 * durations[shorter] }
                    ))
                }
            }
        }
        return trims
    }

    /// Whether the frames of both videos at a possible trim's times are alike: all three, as for a photo
    /// taken at another time. One in the middle isn't enough. A clip that starts like another and then
    /// shows something else would pass whenever its middle falls where they are still the same.
    public static func isTrim(shorter: [PictureLook], longer: [PictureLook]) -> Bool {
        shorter.count == LikelyCopy.frameShares.count && longer.count == shorter.count
            && zip(shorter, longer).allSatisfy { LookMatcher($0).isSimilar($1, isNearInTime: false) }
    }

    /// Puts the groups that would free the most first, then the ones with the most copies, then the
    /// newest.
    public static func sorted(_ groups: [CopyGroup]) -> [CopyGroup] {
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

/// Finds pictures by how red they are, so a comparison skips most of those that can't match.
private struct ColorIndex {
    private var positions = [[Int]](repeating: [], count: 256)

    init(_ looks: [PictureLook]) {
        for (position, look) in looks.enumerated() {
            positions[Int(look.red)].append(position)
        }
    }

    func near(_ look: PictureLook, within limit: Int) -> some Sequence<Int> {
        let red = Int(look.red)
        return positions[max(red - limit, 0)...min(red + limit, 255)].joined()
    }
}

/// Finds pictures by when they were taken.
private struct TimeIndex {
    private let order: [(date: Double, position: Int)]

    init(_ dates: [Double?]) {
        order = dates.enumerated()
            .compactMap { position, date in date.map { (date: $0, position: position) } }
            .sorted { $0.date < $1.date }
    }

    func near(_ date: Double?, within seconds: Double) -> [Int] {
        guard let date else { return [] }
        var first = 0
        var end = order.count
        while first < end {
            let middle = (first + end) / 2
            if order[middle].date < date - seconds {
                first = middle + 1
            } else {
                end = middle
            }
        }
        return order[first...].prefix { $0.date <= date + seconds }.map(\.position)
    }
}
