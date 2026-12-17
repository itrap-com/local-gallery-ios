import Foundation

/// An app-local list of PhotoKit identifiers (Favorites, Hidden), most recently added first,
/// without duplicates.
///
/// These lists never touch the photo library. An identifier whose item has gone simply matches
/// nothing; the list is never treated as proof that an item exists.
public struct IdentifierList: StoredList {
    public private(set) var ids: [String] {
        didSet { members = Set(ids) }
    }

    /// The same identifiers, for quick lookups: a grid asks about every tile.
    private var members: Set<String>

    public init() {
        self.init(ids: [])
    }

    public init(ids: [String]) {
        var seen = Set<String>()
        self.ids = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        members = seen
    }

    public static func == (a: IdentifierList, b: IdentifierList) -> Bool {
        a.ids == b.ids
    }

    public func contains(_ id: String) -> Bool {
        members.contains(id)
    }

    /// What one change did to the list, so it can be taken back exactly. Kept in memory only.
    public struct Change: Equatable, Sendable {
        /// Identifiers the change put in.
        public fileprivate(set) var added: [String] = []
        /// Identifiers the change took out, with the places they had, first place first.
        fileprivate var removed: [Removal] = []

        fileprivate struct Removal: Equatable, Sendable {
            let id: String
            let index: Int
        }

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty }
    }

    /// Favorites every identifier unless all of them already are; then it removes them all.
    /// This is the batch rule for a selection: one tap makes the whole selection agree.
    @discardableResult
    public mutating func toggle(_ batch: [String]) -> Change {
        let wanted = batch.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return Change() }
        return wanted.allSatisfy(contains) ? remove(wanted) : add(wanted)
    }

    /// Puts new identifiers first. Ones already in the list stay where they are.
    @discardableResult
    public mutating func add(_ batch: [String]) -> Change {
        var seen = members
        let added = batch.filter { !$0.isEmpty && seen.insert($0).inserted }
        ids.insert(contentsOf: added, at: 0)
        return Change(added: added)
    }

    @discardableResult
    public mutating func remove(_ batch: [String]) -> Change {
        let removing = Set(batch)
        let removed = ids.enumerated()
            .filter { removing.contains($0.element) }
            .map { Change.Removal(id: $0.element, index: $0.offset) }
        ids.removeAll { removing.contains($0) }
        return Change(removed: removed)
    }

    /// Takes a change back. Later changes to other identifiers stay.
    public mutating func undo(_ change: Change) {
        let added = Set(change.added)
        var restored = ids.filter { !added.contains($0) }
        var present = Set(restored)
        for removal in change.removed where present.insert(removal.id).inserted {
            restored.insert(removal.id, at: min(removal.index, restored.count))
        }
        ids = restored
    }

    /// Puts another identifier in the place of each one that is going away, such as a deleted
    /// duplicate's kept copy. An identifier that is already in the list isn't repeated.
    public mutating func replace(_ replacements: [String: String]) {
        guard ids.contains(where: { replacements[$0] != nil }) else { return }
        self = IdentifierList(ids: ids.map { replacements[$0] ?? $0 })
    }

    // MARK: Storage format

    private struct Stored: Codable {
        var version: Int
        var ids: [String]
    }

    public static let formatVersion = 1

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Stored(version: Self.formatVersion, ids: ids))
    }

    /// Reads a stored list. Returns nil for data written by a newer format, so it is never
    /// overwritten by a downgrade; throws for damaged data.
    public static func decode(_ data: Data) throws -> IdentifierList? {
        guard try FormatVersion.read(from: data) <= formatVersion else { return nil }
        return IdentifierList(ids: try JSONDecoder().decode(Stored.self, from: data).ids)
    }
}
