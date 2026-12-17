import GalleryCore
import Photos

/// What the copies that stay take over in Photos from the ones that go: their place in the owner's
/// albums, and the heart. It is made in the same change as the deletion, so either all of it happens or,
/// when the owner cancels, nothing.
struct CopyHandover: Sendable {
    private var albums: [(album: PHAssetCollection, copies: [PHAsset])] = []
    private var favorites: [PHAsset] = []

    /// Goes through all of the owner's albums, so it is never called on the main thread.
    init(_ plan: CleanupPlan, assets: [String: PHAsset]) {
        guard !plan.deletions.isEmpty else { return }
        let ids = plan.deletions + Set(plan.keptCopies.values)
        for album in Self.ownAlbums() where album.canPerform(.addContent) {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "localIdentifier IN %@", ids)
            var members = Set<String>()
            PHAsset.fetchAssets(in: album, options: options)
                .enumerateObjects { asset, _, _ in members.insert(asset.localIdentifier) }
            let joining = plan.joining(members).compactMap { assets[$0] }
            if !joining.isEmpty {
                albums.append((album, joining))
            }
        }
        let loved = plan.deletions.filter { assets[$0]?.isFavorite == true }.compactMap { plan.keptCopies[$0] }
        favorites = Set(loved).compactMap { assets[$0] }.filter { !$0.isFavorite && $0.canPerform(.properties) }
    }

    /// The copies it changes.
    var changedIDs: [String] {
        Array(Set((albums.flatMap(\.copies) + favorites).map(\.localIdentifier)))
    }

    /// Adds its requests to the change that is being made. Photos only allows that inside a change block.
    func request() {
        for (album, copies) in albums {
            PHAssetCollectionChangeRequest(for: album)?.addAssets(copies as NSArray)
        }
        for copy in favorites {
            PHAssetChangeRequest(for: copy).isFavorite = true
        }
    }

    /// The albums the owner made or synced. Shared ones are left out, because adding to them would show
    /// a photo to other people. With limited access, iOS shows Gallery no albums.
    static func ownAlbums() -> [PHAssetCollection] {
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { album, _, _ in
                if album.assetCollectionSubtype != .albumCloudShared, album.assetCollectionSubtype != .albumMyPhotoStream {
                    albums.append(album)
                }
            }
        return albums
    }
}
