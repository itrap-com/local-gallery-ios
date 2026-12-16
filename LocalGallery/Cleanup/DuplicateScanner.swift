import Foundation
import GalleryCore
import Photos

/// What a duplicate scan looks for.
enum DuplicateKind: Sendable {
    /// Photos and videos whose files match byte for byte.
    case identical
    /// Photos that look alike.
    case similar
}

/// Finds copies among the items Gallery shows. Hidden items, bursts and shared albums are left out.
/// Everything runs on this iPhone and off the main thread.
enum DuplicateScanner {
    struct Findings: Sendable {
        let groups: [CopyGroup]
        let checkedCount: Int
        /// Items that couldn't be read, usually because the original is only in iCloud.
        let unreadableCount: Int
    }

    /// Where a scan is.
    enum Progress: Sendable {
        /// Listing the library.
        case starting
        /// Reading items one by one.
        case reading(done: Int, total: Int)
        /// Reading likely copies in full.
        case confirming(done: Int, total: Int)
        /// Comparing every photo with every other.
        case grouping
    }

    /// Returns nil when cancelled. What was read by then is kept, so the next scan is shorter.
    static func scan(
        _ kind: DuplicateKind,
        favorites: Set<String>,
        collected: Set<String>,
        report: @escaping @MainActor @Sendable (Progress) -> Void
    ) async -> Findings? {
        let scan = Scan(favorites: favorites, filed: albumMembers().union(collected), report: report)
        let findings = switch kind {
        case .identical: await scan.findIdentical()
        case .similar: await scan.findSimilar()
        }
        ScanCacheFile.save(scan.cache)
        return Task.isCancelled ? nil : findings
    }

    /// Sizes of the given items on this iPhone, handed over in batches. Items that can't be read are
    /// left out. There is no public way to ask for a size without reading, so this reads the files.
    static func measure(_ assets: [PHAsset], report: @escaping @MainActor @Sendable ([String: Int64]) -> Void) async {
        var cache = ScanCacheFile.load()
        var sizes: [String: Int64] = [:]
        for (index, asset) in assets.enumerated() {
            if Task.isCancelled { break }
            let id = asset.localIdentifier
            if let known = cache.entry(for: id, stamp: asset.changeStamp)?.byteCount {
                sizes[id] = known
            } else if let content = try? await ContentReader.content(of: asset) {
                sizes[id] = content.byteCount
                cache.update(id, stamp: asset.changeStamp) {
                    $0.content = content.hash
                    $0.byteCount = content.byteCount
                }
            }
            if sizes.count >= 24 || index == assets.count - 1 {
                await report(sizes)
                sizes = [:]
            }
        }
        ScanCacheFile.save(cache)
    }

    /// Forgets what earlier scans read. The next scan reads everything again.
    static func clearCache() {
        ScanCacheFile.remove()
    }

    /// Everything in the owner's own albums.
    private static func albumMembers() -> Set<String> {
        var ids = Set<String>()
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { album, _, _ in
                guard album.assetCollectionSubtype != .albumCloudShared,
                      album.assetCollectionSubtype != .albumMyPhotoStream
                else { return }
                MediaFetch.collection(album).enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
            }
        return ids
    }
}

extension PHAsset {
    /// When the item last changed, or 0 when iOS doesn't say.
    var changeStamp: Double { modificationDate?.timeIntervalSince1970 ?? 0 }
}

/// The state of one scan. It is used by one task from start to end.
private final class Scan {
    private(set) var cache = ScanCacheFile.load()
    private let library: PHFetchResult<PHAsset>
    private let items: [Item]
    private let report: @MainActor @Sendable (DuplicateScanner.Progress) -> Void

    private struct Item {
        /// Position in `library`. Holding tens of thousands of assets would take far more memory.
        let index: Int
        let isVideo: Bool
        let width: Int
        let height: Int
        var copy: CopyCandidate
    }

    private struct Shape: Hashable {
        let isVideo: Bool
        let width: Int
        let height: Int
    }

    init(
        favorites: Set<String>,
        filed: Set<String>,
        report: @escaping @MainActor @Sendable (DuplicateScanner.Progress) -> Void
    ) {
        self.report = report
        let options = MediaFetch.options()
        options.includeAssetSourceTypes = .typeUserLibrary
        library = PHAsset.fetchAssets(with: options)
        var items: [Item] = []
        items.reserveCapacity(library.count)
        library.enumerateObjects { asset, index, _ in
            // Deleting a burst's cover would affect all of its shots.
            guard !asset.representsBurst else { return }
            let id = asset.localIdentifier
            var worth: CopyWorth = []
            if favorites.contains(id) || asset.isFavorite { worth.insert(.favorite) }
            if filed.contains(id) { worth.insert(.inAlbum) }
            if asset.mediaSubtypes.contains(.photoLive) { worth.insert(.motion) }
            items.append(Item(
                index: index,
                isVideo: asset.mediaType == .video,
                width: asset.pixelWidth,
                height: asset.pixelHeight,
                copy: CopyCandidate(
                    id: id,
                    date: (asset.creationDate ?? asset.modificationDate)?.timeIntervalSince1970,
                    stamp: asset.changeStamp,
                    pixelCount: asset.pixelWidth * asset.pixelHeight,
                    worth: worth
                )
            ))
        }
        self.items = items
        cache.keepOnly(Set(items.map(\.copy.id)))
    }

    /// Narrows the library down in three steps, so few files are read in full: identical copies have
    /// the same kind and pixel size, then the same first bytes, then the same content.
    func findIdentical() async -> DuplicateScanner.Findings {
        let sameShape = repeated(items) { Shape(isVideo: $0.isVideo, width: $0.width, height: $0.height) }
        var openings: [String: String] = [:]
        var unreadable = await read(
            sameShape, progress: DuplicateScanner.Progress.reading, known: { $0.opening != nil }
        ) { asset in
            try await ContentReader.opening(of: asset)
        } remember: { item, opening in
            self.cache.update(item.copy.id, stamp: item.copy.stamp) { $0.opening = opening }
            openings[item.copy.id] = opening
        } recall: { item, entry in
            openings[item.copy.id] = entry.opening
        }

        let sameOpening = repeated(sameShape) { openings[$0.copy.id] }
        var contents: [String: ContentReader.Content] = [:]
        unreadable += await read(
            sameOpening,
            progress: DuplicateScanner.Progress.confirming,
            known: { $0.content != nil && $0.byteCount != nil }
        ) { asset in
            try await ContentReader.content(of: asset)
        } remember: { item, content in
            self.cache.update(item.copy.id, stamp: item.copy.stamp) {
                $0.content = content.hash
                $0.byteCount = content.byteCount
            }
            contents[item.copy.id] = content
        } recall: { item, entry in
            contents[item.copy.id] = ContentReader.Content(hash: entry.content ?? "", byteCount: entry.byteCount ?? 0)
        }

        let measured = sameOpening.map { item in
            CopyCandidate(
                id: item.copy.id,
                date: item.copy.date,
                stamp: item.copy.stamp,
                pixelCount: item.copy.pixelCount,
                worth: item.copy.worth,
                byteCount: contents[item.copy.id]?.byteCount
            )
        }
        return DuplicateScanner.Findings(
            groups: CopyGrouping.exact(measured) { contents[$0.id]?.hash },
            checkedCount: items.count,
            unreadableCount: unreadable
        )
    }

    func findSimilar() async -> DuplicateScanner.Findings {
        let photos = items.filter { !$0.isVideo }
        var looks: [String: PictureLook] = [:]
        let unreadable = await read(
            photos, progress: DuplicateScanner.Progress.reading, known: { $0.look != nil }
        ) { asset in
            guard let look = PictureSampler.look(of: asset) else { throw CocoaError(.fileReadUnknown) }
            return look
        } remember: { item, look in
            self.cache.update(item.copy.id, stamp: item.copy.stamp) { $0.look = look }
            looks[item.copy.id] = look
        } recall: { item, entry in
            looks[item.copy.id] = entry.look
        }

        await report(.grouping)
        let groups = CopyGrouping.similar(
            photos.compactMap { item in looks[item.copy.id].map { (item: item.copy, look: $0) } },
            isCancelled: { Task.isCancelled }
        )
        return DuplicateScanner.Findings(
            groups: groups ?? [],
            checkedCount: photos.count,
            unreadableCount: unreadable
        )
    }

    /// The items that share a key with at least one other item. Items without a key are left out.
    private func repeated<Key: Hashable>(_ items: [Item], by key: (Item) -> Key?) -> [Item] {
        let keys = items.map(key)
        let counts = keys.reduce(into: [Key: Int]()) { counts, key in
            if let key { counts[key, default: 0] += 1 }
        }
        return zip(items, keys).compactMap { item, key in
            guard let key, counts[key, default: 0] > 1 else { return nil }
            return item
        }
    }

    /// Reads items, four at a time, that earlier scans don't already know. Returns how many couldn't
    /// be read. Items iOS won't let Gallery delete are skipped: there is nothing to decide about them.
    private func read<Output: Sendable>(
        _ items: [Item],
        progress: (Int, Int) -> DuplicateScanner.Progress,
        known: (ScanCache.Entry) -> Bool,
        _ work: @escaping @Sendable (PHAsset) async throws -> Output,
        remember: (Item, Output) -> Void,
        recall: (Item, ScanCache.Entry) -> Void
    ) async -> Int {
        var waiting: [Item] = []
        for item in items {
            if let entry = cache.entry(for: item.copy.id, stamp: item.copy.stamp), known(entry) {
                recall(item, entry)
            } else {
                waiting.append(item)
            }
        }
        var done = items.count - waiting.count
        var unreadable = 0
        await report(progress(done, items.count))
        var nextReport = ContinuousClock.now
        // iOS may end Gallery while it is in the background, and a first scan can take many minutes.
        var nextSave = ContinuousClock.now + .seconds(60)

        await withTaskGroup(of: (Int, Output?).self) { group in
            var next = 0
            func startNext(_ group: inout TaskGroup<(Int, Output?)>) {
                while next < waiting.count, !Task.isCancelled {
                    let position = next
                    next += 1
                    let asset = library.object(at: waiting[position].index)
                    if asset.canPerform(.delete) {
                        group.addTask { (position, try? await work(asset)) }
                        return
                    }
                    done += 1
                }
            }
            for _ in 0..<4 {
                startNext(&group)
            }
            while let (position, output) = await group.next() {
                done += 1
                if let output {
                    remember(waiting[position], output)
                } else if !Task.isCancelled {
                    unreadable += 1
                }
                if ContinuousClock.now >= nextReport {
                    nextReport = .now + .milliseconds(100)
                    await report(progress(done, items.count))
                }
                if ContinuousClock.now >= nextSave {
                    ScanCacheFile.save(cache)
                    nextSave = .now + .seconds(60)
                }
                startNext(&group)
            }
        }
        return unreadable
    }
}

/// Where a scan's results are kept between scans. iOS may clear it at any time, and it isn't part of
/// backups.
private enum ScanCacheFile {
    private static var url: URL {
        URL.cachesDirectory.appendingPathComponent("duplicate-scan.json", isDirectory: false)
    }

    static func load() -> ScanCache {
        (try? Data(contentsOf: url)).map(ScanCache.decode) ?? ScanCache()
    }

    static func save(_ cache: ScanCache) {
        try? cache.encoded().write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
