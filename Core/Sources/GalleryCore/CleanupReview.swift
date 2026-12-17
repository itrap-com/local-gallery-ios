/// A size made of known parts. `isComplete` is false when some item's size couldn't be read.
public struct SizeTotal: Equatable, Sendable {
    public internal(set) var bytes: Int64 = 0
    public internal(set) var isComplete = true

    public init(bytes: Int64 = 0, isComplete: Bool = true) {
        self.bytes = bytes
        self.isComplete = isComplete
    }
}

/// The owner's review of a duplicate scan: in each group one copy stays, and the copies marked for
/// deletion are listed one by one.
///
/// Nothing is ever deleted because it isn't mentioned: only an item in `marked` can go, and a kept
/// copy is never in `marked`.
public struct CleanupReview: Equatable, Sendable {
    public enum CopyState: Sendable {
        case kept
        case marked
        /// Stays, and so does the kept copy.
        case skipped
    }

    public private(set) var groups: [CopyGroup]
    public private(set) var marked: Set<String> = []
    /// What the owner chose to keep in an earlier review. Only they can mark it.
    public let spared: Set<String>
    private let kind: CleanupKind

    /// Starts with the suggested copies marked.
    public init(groups: [CopyGroup] = [], kind: CleanupKind = .similar, sparing spared: Set<String> = []) {
        self.groups = groups
        self.spared = spared
        self.kind = kind
        markSuggested()
    }

    public func state(of id: String, in group: CopyGroup) -> CopyState {
        if id == group.keptID { return .kept }
        return marked.contains(id) ? .marked : .skipped
    }

    // MARK: Choosing

    /// Marks every copy that has nothing the kept one lacks: identical ones, as on Android, and smaller
    /// ones. Similar pictures are never suggested, because each one is a different photo until the
    /// owner says otherwise.
    public mutating func markSuggested() {
        guard kind == .duplicates else { return }
        for group in groups {
            guard let kept = group.kept else { continue }
            marked.formUnion(group.others.filter { $0.isCovered(by: kept) && !spared.contains($0.id) }.map(\.id))
        }
    }

    public mutating func clearMarks() {
        marked = []
    }

    /// Keeps another copy of the group. Copies trade places: the one that stayed until now takes over
    /// the new one's mark. But no mark outlives its reason, so a copy that has something the new one
    /// lacks, such as more pixels, isn't marked any more.
    ///
    /// A similar picture never gets a mark that way, because it is a photo of its own and the owner
    /// didn't choose it. What the owner marked stays marked.
    public mutating func keep(_ id: String, in groupID: CopyGroup.ID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }),
              groups[index].keptID != id,
              let kept = groups[index].copies.first(where: { $0.id == id })
        else { return }
        let former = groups[index].keptID
        groups[index].keptID = id
        let wasMarked = marked.remove(id) != nil
        guard kind == .duplicates else { return }
        for copy in groups[index].others {
            if !copy.isCovered(by: kept) {
                marked.remove(copy.id)
            } else if copy.id == former, wasMarked, !spared.contains(former) {
                marked.insert(copy.id)
            }
        }
    }

    /// Marks or skips one copy. The kept copy can't be marked.
    public mutating func toggle(_ id: String, in groupID: CopyGroup.ID) {
        guard let group = groups.first(where: { $0.id == groupID }),
              group.others.contains(where: { $0.id == id })
        else { return }
        if marked.remove(id) == nil {
            marked.insert(id)
        }
    }

    /// Marks or clears every copy of a group but the kept one.
    public mutating func setOthersMarked(_ isMarked: Bool, in groupID: CopyGroup.ID) {
        guard let others = groups.first(where: { $0.id == groupID })?.others.map(\.id) else { return }
        if isMarked {
            marked.formUnion(others)
        } else {
            marked.subtract(others)
        }
    }

    /// A group the owner took out of the review, with what it takes to put it back.
    public struct Dismissal: Equatable, Sendable {
        fileprivate let group: CopyGroup
        fileprivate let index: Int
        fileprivate let marked: Set<String>

        public var ids: [String] { group.copies.map(\.id) }
    }

    /// Takes a group out of the review, so everything in it stays.
    public mutating func dismiss(_ groupID: CopyGroup.ID) -> Dismissal? {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return nil }
        let group = groups.remove(at: index)
        let dismissal = Dismissal(group: group, index: index, marked: marked.intersection(group.copies.map(\.id)))
        marked.subtract(dismissal.marked)
        return dismissal
    }

    /// Puts a group back where it was, with its marks.
    public mutating func restore(_ dismissal: Dismissal) {
        guard !groups.contains(where: { $0.id == dismissal.group.id }) else { return }
        groups.insert(dismissal.group, at: min(dismissal.index, groups.count))
        marked.formUnion(dismissal.marked)
    }

    // MARK: Totals

    public func markedCount(in groupID: CopyGroup.ID? = nil) -> Int {
        markedCopies(in: groupID).count
    }

    public func markedSize(in groupID: CopyGroup.ID? = nil) -> SizeTotal {
        markedCopies(in: groupID).reduce(into: SizeTotal()) { total, copy in
            if let bytes = copy.byteCount {
                total.bytes += bytes
            } else {
                total.isComplete = false
            }
        }
    }

    private func markedCopies(in groupID: CopyGroup.ID?) -> [CopyCandidate] {
        groups
            .filter { groupID == nil || $0.id == groupID }
            .flatMap { group in group.others.filter { marked.contains($0.id) } }
    }

    // MARK: Library changes

    /// Fills in sizes measured after grouping. The groups stay where they are: the owner may be
    /// looking at them.
    public mutating func setSizes(_ sizes: [String: Int64]) {
        for index in groups.indices {
            groups[index].setSizes(sizes)
        }
    }

    /// Takes note of new change stamps after Gallery itself changed a kept copy, so the next check
    /// doesn't mistake that for somebody else's change. An edit made elsewhere in the same moment goes
    /// unnoticed, but Photos keeps the original under it.
    public mutating func restamp(_ stamps: [String: Double]) {
        for group in groups.indices {
            for copy in groups[group].copies.indices {
                if let stamp = stamps[groups[group].copies[copy].id] {
                    groups[group].copies[copy].stamp = stamp
                }
            }
        }
    }

    /// Drops items that left the library or were hidden. A group whose kept copy is gone keeps the
    /// best copy left, and nothing in it stays marked: the owner marked the others because that copy
    /// would stay.
    public mutating func forget(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        marked.subtract(ids)
        groups = groups.compactMap { group in
            guard group.copies.contains(where: { ids.contains($0.id) }) else { return group }
            var group = group
            group.copies.removeAll { ids.contains($0.id) }
            guard group.copies.count >= 2, let best = group.copies.first else {
                marked.subtract(group.copies.map(\.id))
                return nil
            }
            if ids.contains(group.keptID) {
                group.keptID = best.id
                marked.subtract(group.copies.map(\.id))
            }
            return group
        }
    }

    /// What is safe to delete now, in one group or in all of them.
    ///
    /// `stamps` holds the change stamp of every item still visible in the library. A group is left
    /// alone when its kept copy is gone or when the kept copy or a marked one changed after the scan:
    /// they may not be copies of each other any more.
    public func plan(for groupID: CopyGroup.ID? = nil, stamps: [String: Double]) -> CleanupPlan {
        var plan = CleanupPlan()
        for group in groups where groupID == nil || group.id == groupID {
            let going = group.others.filter { marked.contains($0.id) && stamps[$0.id] != nil }
            guard !going.isEmpty, let kept = group.kept else { continue }
            guard stamps[kept.id] == kept.stamp, going.allSatisfy({ stamps[$0.id] == $0.stamp }) else {
                plan.changedGroups += 1
                continue
            }
            for copy in going {
                plan.deletions.append(copy.id)
                plan.keptCopies[copy.id] = kept.id
            }
        }
        return plan
    }
}

/// The outcome of checking a review against the library right before deleting.
public struct CleanupPlan: Equatable, Sendable {
    public internal(set) var deletions: [String] = []
    /// For each deletion, the copy that stays. It takes over the deleted one's place in albums,
    /// favorites and collections.
    public internal(set) var keptCopies: [String: String] = [:]
    /// Groups left alone because something in them changed after the scan.
    public internal(set) var changedGroups = 0

    public init() {}

    /// The kept copies that should join an album: a copy of theirs in it goes, and they aren't in it
    /// themselves. `members` are the album's items.
    public func joining(_ members: Set<String>) -> [String] {
        var present = members
        return deletions.compactMap { id in
            guard members.contains(id), let kept = keptCopies[id], present.insert(kept).inserted else { return nil }
            return kept
        }
    }
}
