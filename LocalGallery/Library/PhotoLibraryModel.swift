import Foundation
import GalleryCore
import Observation
import Photos
import PhotosUI
import UIKit

/// App-wide library state: what iOS lets Gallery read, the shared image cache, the settings and the
/// app-local favorites, hidden items and collections. Each grid owns its own `MediaFeed`.
///
/// Deletes go through PhotoKit, and iOS asks the owner to confirm each one; the editor saves through
/// PhotoKit too. Image requests never allow network access, so iCloud-only originals are never
/// downloaded.
@MainActor
@Observable
final class PhotoLibraryModel {
    private(set) var access: LibraryAccess
    private(set) var isUnavailable = false
    /// Changes whenever access changes, so feeds know to fetch again.
    private(set) var accessGeneration = 0

    /// True while the Hidden album has been unlocked in this session; the privacy shield covers
    /// the app switcher's snapshot meanwhile.
    var isHiddenUnlocked = false

    let imageManager = PHCachingImageManager()
    let favorites = IdentifierStore(fileName: "favorites.json")
    /// Items hidden from Gallery's views. A view filter only: originals are untouched. While this
    /// list can't be read, no grid shows anything, because Gallery can't tell what to leave out.
    let hidden = IdentifierStore(fileName: "hidden.json", asksWhenDamaged: true) { store in
        MediaFetch.hiddenIDs.set(store.state == .ready ? Set(store.value.ids) : nil)
    }
    let collections = LocalStore<CollectionShelf>(fileName: "collections.json")
    /// Albums and collections the owner pinned to the front of the Albums tab.
    let pins = IdentifierStore(fileName: "pinned-albums.json")
    let settings = LocalStore<GallerySettings>(fileName: "settings.json")
    /// Groups of copies the owner chose to keep, so later scans leave them out.
    let keptGroups = LocalStore<KeptGroups>(fileName: "kept-groups.json")
    let undo = UndoCenter()

    /// Grid columns, shared by every grid; pinch or the Library menu changes it.
    var gridColumns: Int {
        get { settings.value.columns }
        set { settings.update { $0.columns = newValue } }
    }

    init() {
        access = LibraryAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Re-reads authorization and availability. Runs at launch and whenever the app becomes active,
    /// so a change made in Settings takes effect without a restart.
    func refreshAccess() {
        let current = LibraryAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        let unavailable = current.canRead && PHPhotoLibrary.shared().unavailabilityReason != nil
        if current != access || unavailable != isUnavailable {
            access = current
            isUnavailable = unavailable
            accessGeneration += 1
        }
    }

    /// Reads the lists that couldn't be read before, for example because the phone was locked.
    func loadStores() {
        hidden.load()
        favorites.load()
        collections.load()
        pins.load()
        settings.load()
        keptGroups.load()
    }

    func requestAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refreshAccess()
    }

    /// Lets the user change a limited selection from inside Gallery instead of a system nag.
    func presentLimitedLibraryPicker() {
        guard let top = Self.topViewController() else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    /// Deletes through PhotoKit, which shows its own confirmation. Returns false when the owner
    /// cancels; throws for other failures.
    ///
    /// For a deleted duplicate, `keptCopies` names the copy that stays. It takes over the duplicate's
    /// place in Gallery's favorites and collections, and `handover` does the same in Photos.
    func delete(
        _ assets: [PHAsset], keptCopies: [String: String] = [:], handover: CopyHandover? = nil
    ) async throws -> Bool {
        guard !assets.isEmpty else { return false }
        do {
            // One change, so iOS asks once and a "no" undoes the handover as well.
            try await PHPhotoLibrary.shared().performChanges {
                handover?.request()
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            let ids = assets.map(\.localIdentifier)
            favorites.update {
                $0.replace(keptCopies)
                $0.remove(ids)
            }
            collections.update {
                $0.replace(keptCopies)
                $0.forget(ids)
            }
            hidden.update { _ = $0.remove(ids) }
            return true
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return false
        }
    }

    // MARK: Organizing

    /// Favorites every item, or clears them all when every one already is a favorite.
    func toggleFavorites(_ ids: [String]) {
        toggle(ids, in: favorites, added: "Added to Favorites", removed: "Removed from Favorites")
    }

    /// Hides every item from Gallery's views, or shows them all again when every one is hidden.
    func toggleHidden(_ ids: [String]) {
        toggle(ids, in: hidden, added: "Hidden from Gallery views", removed: "Restored to Gallery views")
    }

    private func toggle(_ ids: [String], in store: IdentifierStore, added: String, removed: String) {
        let change = store.update { $0.toggle(ids) }
        guard !change.isEmpty else { return }
        undo.show(change.added.isEmpty ? removed : added) {
            store.update { $0.undo(change) }
        }
    }

    func add(_ ids: [String], to collection: LocalCollection.ID) {
        guard let name = collections.value[collection]?.name else { return }
        let change = collections.update { $0.add(ids, to: collection) }
        guard !change.isEmpty else {
            undo.dismiss()
            return
        }
        undo.show("Added to \(name)") { [collections] in
            collections.update { $0.undo(change, in: collection) }
        }
    }

    func remove(_ ids: [String], from collection: LocalCollection.ID) {
        guard let name = collections.value[collection]?.name else { return }
        let change = collections.update { $0.remove(ids, from: collection) }
        guard !change.isEmpty else { return }
        undo.show("Removed from \(name)") { [collections] in
            collections.update { $0.undo(change, in: collection) }
        }
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}
