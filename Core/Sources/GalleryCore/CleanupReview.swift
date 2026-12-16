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
    public private(set) var marked: Set<String>
    /// Whether the copies in a group are the same picture, not different ones that look alike.
    private let areIdentical: Bool

    /// Identical copies start marked, as on Android. Similar pictures start unmarked: each one is a
    /// different photo until the owner says otherwise.
    public init(groups: [CopyGroup] = [], areIdentical: Bool = false) {
        self.groups = groups
        self.areIdentical = areIdentical
        marked = areIdentical ? Set(groups.flatMap { $0.others.map(\.id) }) : []
    }

    public func state(of id: String, in group: CopyGroup) -> CopyState {
        if id == group.keptID { return .kept }
        return marked.contains(id) ? .marked : .skipped
    }

    // MARK: Choosing

    /// Keeps another copy of the group. Identical copies trade places: the one that stayed until now
    /// takes over the new one's mark. A similar picture is never marked that way, because it is a
    /// photo of its own and the owner didn't choose it.
    public mutating func keep(_ id: String, in groupID: CopyGroup.ID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }),
              groups[index].keptID != id,
              groups[index].copies.contains(where: { $0.id == id })
        else { return }
        if marked.remove(id) != nil, areIdentical {
            marked.insert(groups[index].keptID)
        }
        groups[index].keptID = id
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

    /// Marks or clears every copy but the kept one, in one group or, with nil, in all of them.
    public mutating func setOthersMarked(_ isMarked: Bool, in groupID: CopyGroup.ID? = nil) {
        for group in groups where groupID == nil || group.id == groupID {
            let others = group.others.map(\.id)
            if isMarked {
                marked.formUnion(others)
            } else {
                marked.subtract(others)
            }
        }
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
        for group in groups.indices {
            for copy in groups[group].copies.indices {
                if let bytes = sizes[groups[group].copies[copy].id] {
                    groups[group].copies[copy].byteCount = bytes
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
            guard !going.isEmpty, let kept = group.copies.first(where: { $0.id == group.keptID }) else { continue }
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
    /// For each deletion, the copy that stays, so Gallery's own favorites and collections can follow.
    public internal(set) var keptCopies: [String: String] = [:]
    /// Groups left alone because something in them changed after the scan.
    public internal(set) var changedGroups = 0

    public init() {}
}
