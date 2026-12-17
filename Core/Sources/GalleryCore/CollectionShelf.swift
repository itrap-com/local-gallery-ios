import Foundation

/// A named set of items the owner put together inside Gallery. Photos never hears about it, and the
/// items stay where they are.
public struct LocalCollection: Equatable, Identifiable, Sendable {
    public let id: String
    public fileprivate(set) var name: String
    /// Most recently added first.
    public fileprivate(set) var items: IdentifierList
}

/// Every local collection, most recently changed first, as on Android.
public struct CollectionShelf: Equatable, Sendable {
    public private(set) var collections: [LocalCollection] = []

    public init() {}

    public static let maxNameLength = 80

    /// Trims the ends, joins runs of spaces and caps the length. Returns nil when nothing is left.
    public static func cleanName(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return words.joined(separator: " ").prefix(maxNameLength).trimmingCharacters(in: .whitespaces)
    }

    public subscript(id: LocalCollection.ID) -> LocalCollection? {
        collections.first { $0.id == id }
    }

    /// Creates a collection, optionally with items in it. Returns its id, or nil for a blank name.
    @discardableResult
    public mutating func create(
        named raw: String,
        items: [String] = [],
        id: LocalCollection.ID = UUID().uuidString
    ) -> LocalCollection.ID? {
        guard let name = Self.cleanName(raw), self[id] == nil else { return nil }
        collections.insert(LocalCollection(id: id, name: name, items: IdentifierList(ids: items)), at: 0)
        return id
    }

    /// Renames a collection. A blank name changes nothing.
    public mutating func rename(_ id: LocalCollection.ID, to raw: String) {
        guard let name = Self.cleanName(raw) else { return }
        change(id) { $0.name = name }
    }

    /// Deletes a collection. Its items stay in the library.
    public mutating func delete(_ id: LocalCollection.ID) {
        collections.removeAll { $0.id == id }
    }

    @discardableResult
    public mutating func add(_ items: [String], to id: LocalCollection.ID) -> IdentifierList.Change {
        change(id) { $0.items.add(items) } ?? IdentifierList.Change()
    }

    @discardableResult
    public mutating func remove(_ items: [String], from id: LocalCollection.ID) -> IdentifierList.Change {
        change(id) { $0.items.remove(items) } ?? IdentifierList.Change()
    }

    public mutating func undo(_ itemChange: IdentifierList.Change, in id: LocalCollection.ID) {
        change(id) { $0.items.undo(itemChange) }
    }

    /// Forgets items that were deleted from the library.
    public mutating func forget(_ items: [String]) {
        for index in collections.indices {
            collections[index].items.remove(items)
        }
    }

    /// Lets the kept copy take the place of each deleted duplicate.
    public mutating func replace(_ replacements: [String: String]) {
        for index in collections.indices {
            collections[index].items.replace(replacements)
        }
    }

    /// Changes one collection and moves it to the front.
    @discardableResult
    private mutating func change<Result>(
        _ id: LocalCollection.ID,
        _ body: (inout LocalCollection) -> Result
    ) -> Result? {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return nil }
        var collection = collections.remove(at: index)
        let result = body(&collection)
        collections.insert(collection, at: 0)
        return result
    }
}

extension CollectionShelf: StoredList {
    private struct Stored: Codable {
        struct Collection: Codable {
            var id: String
            var name: String
            var items: [String]
        }

        var version: Int
        var collections: [Collection]
    }

    public static let formatVersion = 1

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Stored(
            version: Self.formatVersion,
            collections: collections.map { .init(id: $0.id, name: $0.name, items: $0.items.ids) }
        ))
    }

    /// Returns nil for data written by a newer format; throws for damaged data. A collection with a
    /// blank name or a repeated id is dropped.
    public static func decode(_ data: Data) throws -> CollectionShelf? {
        guard try FormatVersion.read(from: data) <= formatVersion else { return nil }
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        var shelf = CollectionShelf()
        for collection in stored.collections.reversed() {
            shelf.create(named: collection.name, items: collection.items, id: collection.id)
        }
        return shelf
    }
}
