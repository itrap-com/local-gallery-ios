import Foundation

/// App-local data that Gallery keeps in one small file.
public protocol StoredList: Equatable, Sendable {
    /// The value before anything was saved.
    init()
    func encoded() throws -> Data
    /// Returns nil for data written by a newer Gallery, so it is never overwritten by an older one;
    /// throws for damaged data.
    static func decode(_ data: Data) throws -> Self?
}

/// Reads only the version, so a newer file is recognised even when the rest of it looks different.
enum FormatVersion {
    private struct Header: Decodable {
        let version: Int
    }

    static func read(from data: Data) throws -> Int {
        try JSONDecoder().decode(Header.self, from: data).version
    }
}
