import Foundation

/// Groups of copies the owner chose to keep as they are, so later scans don't bring them up again.
///
/// It holds PhotoKit identifiers only. One whose item is gone simply matches nothing.
public struct KeptGroups: StoredList {
    public private(set) var groups: [Set<String>] = []

    public init() {}

    public mutating func add(_ ids: [String]) {
        let group = Set(ids)
        guard group.count > 1, !covers(ids) else { return }
        groups.removeAll { $0.isSubset(of: group) }
        groups.append(group)
    }

    /// Whether the owner already chose to keep all of these together. A group that gained another photo
    /// since then is new to them.
    public func covers(_ ids: [String]) -> Bool {
        groups.contains { $0.isSuperset(of: ids) }
    }

    /// Everything the owner chose to keep that way.
    public var ids: Set<String> { Set(groups.joined()) }

    // MARK: Storage format

    private struct Stored: Codable {
        var version: Int
        var groups: [[String]]
    }

    public static let formatVersion = 1

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Stored(version: Self.formatVersion, groups: groups.map { $0.sorted() }))
    }

    /// Returns nil for data written by a newer format; throws for damaged data.
    public static func decode(_ data: Data) throws -> KeptGroups? {
        guard try FormatVersion.read(from: data) <= formatVersion else { return nil }
        var kept = KeptGroups()
        for group in try JSONDecoder().decode(Stored.self, from: data).groups {
            kept.add(group)
        }
        return kept
    }
}
