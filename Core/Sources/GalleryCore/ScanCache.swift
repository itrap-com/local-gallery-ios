import Foundation

/// What earlier duplicate scans worked out, so the next one reads only new and changed items.
///
/// It holds identifiers, hashes, sizes and tiny color averages: no names, places, dates or pictures.
/// Losing it costs one slower scan, so damaged or unfamiliar data simply starts over.
public struct ScanCache: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// The item's change stamp when it was read. Any other stamp makes the entry worthless.
        let stamp: Double
        /// Hash of the file's first bytes.
        public var opening: String?
        /// Hash of everything that makes up the item.
        public var content: String?
        public var byteCount: Int64?
        public var look: PictureLook?
        /// How sharp a photo is, from `Sharpness`. Older caches don't have it.
        public var sharpness: Double?

        init(stamp: Double) {
            self.stamp = stamp
        }
    }

    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// What is known about an item, or nil when it was never read or has changed since. An unknown
    /// stamp (0) never matches, so such an item is read every time.
    public func entry(for id: String, stamp: Double) -> Entry? {
        guard stamp != 0, let entry = entries[id], entry.stamp == stamp else { return nil }
        return entry
    }

    /// Adds to what is known about an item, starting over when it has changed.
    public mutating func update(_ id: String, stamp: Double, _ change: (inout Entry) -> Void) {
        guard stamp != 0 else { return }
        var entry = entry(for: id, stamp: stamp) ?? Entry(stamp: stamp)
        change(&entry)
        entries[id] = entry
    }

    /// Forgets every item outside `ids`: deleted, hidden or no longer visible to Gallery.
    public mutating func keepOnly(_ ids: Set<String>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    // MARK: Storage format

    private struct Stored: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    /// Raise this whenever a hash is computed differently, so old values are never compared with new.
    /// 2: looks hold views of their middle, for finding edited copies.
    public static let formatVersion = 2

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Stored(version: Self.formatVersion, entries: entries))
    }

    public static func decode(_ data: Data) -> ScanCache {
        var cache = ScanCache()
        if let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == formatVersion {
            cache.entries = stored.entries
        }
        return cache
    }
}
