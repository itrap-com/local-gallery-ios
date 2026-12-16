import Foundation
import GalleryCore
import Observation
import Photos
import SwiftUI

/// One piece of app-local data (favorites, hidden items, collections or settings), saved in
/// Gallery's own container with complete file protection. Nothing is written to the photo library
/// and nothing is sent anywhere.
@MainActor
@Observable
final class LocalStore<Value: StoredList> {
    enum State {
        case ready
        /// The file is there but iOS keeps it closed, as it does while the phone is locked. Its
        /// contents are unknown, so nothing is written over them.
        case unreadable
        /// A newer Gallery saved the file. It is never overwritten; changes last until Gallery quits.
        case newer
        /// The file can't be understood. It stays in place until `startOver` sets it aside.
        case damaged
    }

    private(set) var value = Value()
    private(set) var state = State.unreadable
    /// The last change couldn't be written, for example because the phone is full.
    @ObservationIgnored private var needsSaving = false

    private let fileName: String
    private let asksWhenDamaged: Bool
    private let didChange: ((LocalStore) -> Void)?

    /// With `asksWhenDamaged`, a damaged file waits for the owner's answer instead of being set
    /// aside at once.
    init(fileName: String, asksWhenDamaged: Bool = false, didChange: ((LocalStore) -> Void)? = nil) {
        self.fileName = fileName
        self.asksWhenDamaged = asksWhenDamaged
        self.didChange = didChange
        load()
    }

    /// Reads the file, unless an earlier try already did, and saves a change that couldn't be saved
    /// before. Runs whenever Gallery becomes active.
    func load() {
        if needsSaving {
            save()
        }
        guard state == .unreadable else { return }
        do {
            if let stored = try Value.decode(try Data(contentsOf: fileURL)) {
                value = stored
                state = .ready
            } else {
                state = .newer
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Nothing was saved yet.
            state = .ready
        } catch is DecodingError {
            state = .damaged
            if !asksWhenDamaged {
                startOver()
            }
        } catch {
            // Still closed; the next try may work.
        }
        didChange?(self)
    }

    /// Keeps a damaged file aside, rather than silently replacing it, and starts with nothing.
    func startOver() {
        guard state == .damaged else { return }
        let aside = fileURL.deletingPathExtension().appendingPathExtension("damaged.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: fileURL, to: aside)
        state = .ready
        didChange?(self)
    }

    /// Changes the value and saves it.
    @discardableResult
    func update<Result>(_ change: (inout Value) -> Result) -> Result {
        var next = value
        let result = change(&next)
        if next != value {
            value = next
            didChange?(self)
            save()
        }
        return result
    }

    /// A control's access to one field. Every change is saved.
    func binding<Field>(_ field: WritableKeyPath<Value, Field>) -> Binding<Field> {
        Binding(
            get: { self.value[keyPath: field] },
            set: { new in self.update { $0[keyPath: field] = new } }
        )
    }

    private var fileURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent(fileName, isDirectory: false)
    }

    private func save() {
        guard state == .ready else { return }
        do {
            try FileManager.default.createDirectory(
                at: URL.applicationSupportDirectory, withIntermediateDirectories: true
            )
            try value.encoded().write(to: fileURL, options: [.atomic, .completeFileProtection])
            needsSaving = false
        } catch {
            // The value stays correct in memory. `load` and the next change try again.
            needsSaving = true
        }
    }
}

typealias IdentifierStore = LocalStore<IdentifierList>

extension LocalStore where Value == IdentifierList {
    var list: IdentifierList { value }

    func contains(_ asset: PHAsset) -> Bool {
        value.contains(asset.localIdentifier)
    }
}
