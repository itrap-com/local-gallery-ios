import Photos

/// The photo library as the test runner sees it, next to the app. With it a test sets up what Gallery
/// can't, and looks at what Gallery did without asking Gallery. iOS asks the owner about the runner too.
enum TestLibrary {
    static var isOpen: Bool {
        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    }

    static func requestAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in }
    }

    static var count: Int {
        PHAsset.fetchAssets(with: nil).count
    }

    /// The pictures of one size whose file name starts with `name`.
    static func pictures(_ name: String, width: Int, height: Int) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "pixelWidth == %d AND pixelHeight == %d", width, height)
        return all(PHAsset.fetchAssets(with: .image, options: options)).filter { asset in
            PHAssetResource.assetResources(for: asset).contains { $0.originalFilename.hasPrefix(name) }
        }
    }

    /// Those of the items that are still in the library, as they are now.
    static func present(_ ids: [String]) -> [PHAsset] {
        all(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
    }

    static func members(ofAlbum title: String) -> [String] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", title)
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
        guard let album = albums.firstObject else { return [] }
        return all(PHAsset.fetchAssets(in: album, options: nil)).map(\.localIdentifier)
    }

    /// Gives a picture a heart and puts it into a new album. iOS doesn't ask the owner about that.
    static func treasure(_ asset: PHAsset, inAlbum title: String, done: @escaping @Sendable (Bool) -> Void) {
        // Photos runs both blocks on queues of its own, so nothing here belongs to the main actor.
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = true
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .addAssets([asset] as NSArray)
        } completionHandler: { isDone, _ in
            done(isDone)
        }
    }

    private static func all(_ result: PHFetchResult<PHAsset>) -> [PHAsset] {
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }
}
