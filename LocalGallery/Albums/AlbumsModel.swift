import Foundation
import GalleryCore
import Observation
import Photos

/// One card in the Albums tab, with the first item of its fetch as the cover.
struct AlbumSummary: Identifiable {
    enum Source {
        case favorites
        /// An album in Photos: the owner's, or one iOS fills by itself.
        case album(PHAssetCollection)
        /// One of Gallery's own collections.
        case collection(LocalCollection.ID)
    }

    let id: String
    let title: String
    let symbol: String
    let count: Int
    let cover: PHAsset?
    let source: Source
    /// Lets SwiftUI notice an edited cover: PhotoKit counts it as equal to the one before the edit.
    private let coverVersion: AssetVersion?

    init(id: String, title: String, symbol: String, assets: PHFetchResult<PHAsset>, source: Source) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.source = source
        count = assets.count
        cover = assets.firstObject
        coverVersion = cover?.version
    }
}

/// Lists albums and collections with their visible item counts and newest item as the cover.
///
/// Counts come from fetches of images and videos only, so they match what the grid shows under
/// limited access. Shared (iCloud) albums are left out: Gallery doesn't download anything.
@MainActor
@Observable
final class AlbumsModel {
    private(set) var system: [AlbumSummary] = []
    private(set) var collections: [AlbumSummary] = []
    private(set) var user: [AlbumSummary] = []
    private(set) var isLoaded = false

    private let relay = ChangeRelay()
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var favoriteIDs: [String] = []
    @ObservationIgnored private var shelf: [LocalCollection] = []

    init() {
        relay.onChange = { [weak self] _ in
            Task { @MainActor in
                self?.reload()
            }
        }
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(relay)
    }

    /// Pass nil to keep the last favorites or collections.
    func reload(favorites: [String]? = nil, collections: [LocalCollection]? = nil) {
        if !isObserving {
            isObserving = true
            PHPhotoLibrary.shared().register(relay)
        }
        favoriteIDs = favorites ?? favoriteIDs
        shelf = collections ?? shelf
        generation += 1
        let token = generation
        let favoriteIDs = favoriteIDs
        let shelf = shelf
        Task.detached(priority: .userInitiated) { [weak self] in
            let system = Self.loadSystem(favoriteIDs: favoriteIDs)
            let collections = Self.loadCollections(shelf)
            let user = Self.loadUser()
            await self?.finish(system: system, collections: collections, user: user, token: token)
        }
    }

    private func finish(system: [AlbumSummary], collections: [AlbumSummary], user: [AlbumSummary], token: Int) {
        guard token == generation else { return }
        self.system = system
        self.collections = collections
        self.user = user
        isLoaded = true
    }

    nonisolated private static let smartAlbums: [(PHAssetCollectionSubtype?, String, String)] = [
        (.smartAlbumRecentlyAdded, "Recently Added", "clock"),
        (.smartAlbumVideos, "Videos", "play.rectangle"),
        (.smartAlbumSelfPortraits, "Selfies", "person.crop.square"),
        (.smartAlbumLivePhotos, "Live Photos", "livephoto"),
        (.smartAlbumScreenshots, "Screenshots", "camera.viewfinder"),
        (.smartAlbumPanoramas, "Panoramas", "pano"),
        (.smartAlbumSlomoVideos, "Slo-mo", "slowmo"),
        (.smartAlbumTimelapses, "Time-lapse", "timelapse"),
        (.smartAlbumBursts, "Bursts", "square.stack.3d.down.right"),
        (.smartAlbumDepthEffect, "Portrait", "cube"),
        (.smartAlbumAnimated, "Animated", "square.stack"),
        (.smartAlbumRAW, "RAW", "r.square"),
        (.smartAlbumCinematic, "Cinematic", "film"),
        // Apple documents this album for iOS 14 and later, but not every SDK has a name for it.
        (PHAssetCollectionSubtype(rawValue: 220), "Screen Recordings", "record.circle"),
    ]

    nonisolated private static func loadSystem(favoriteIDs: [String]) -> [AlbumSummary] {
        var rows: [AlbumSummary] = []
        let favorites = MediaFetch.identifiers(favoriteIDs)
        rows.append(AlbumSummary(
            id: "favorites",
            title: "Favorites",
            symbol: "heart",
            assets: favorites,
            source: .favorites
        ))
        for (subtype, title, symbol) in smartAlbums {
            guard let subtype, let collection = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum, subtype: subtype, options: nil
            ).firstObject else { continue }
            let assets = MediaFetch.collection(collection)
            guard assets.count > 0 else { continue }
            rows.append(AlbumSummary(
                id: collection.localIdentifier,
                title: title,
                symbol: symbol,
                assets: assets,
                source: .album(collection)
            ))
        }
        return rows
    }

    nonisolated private static func loadCollections(_ collections: [LocalCollection]) -> [AlbumSummary] {
        collections.map { collection in
            let assets = MediaFetch.identifiers(collection.items.ids)
            return AlbumSummary(
                id: collection.id,
                title: collection.name,
                symbol: "square.stack.3d.up",
                assets: assets,
                source: .collection(collection.id)
            )
        }
    }

    nonisolated private static func loadUser() -> [AlbumSummary] {
        var rows: [AlbumSummary] = []
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            guard collection.assetCollectionSubtype != .albumCloudShared,
                  collection.assetCollectionSubtype != .albumMyPhotoStream
            else { return }
            let assets = MediaFetch.collection(collection)
            guard assets.count > 0 else { return }
            rows.append(AlbumSummary(
                id: collection.localIdentifier,
                title: collection.localizedTitle ?? "Untitled album",
                symbol: "rectangle.stack",
                assets: assets,
                source: .album(collection)
            ))
        }
        return rows.sorted { lhs, rhs in
            (lhs.cover?.creationDate ?? .distantPast) > (rhs.cover?.creationDate ?? .distantPast)
        }
    }
}
