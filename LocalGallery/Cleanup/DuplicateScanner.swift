import Foundation
import GalleryCore
import Photos

/// Finds copies among the items Gallery shows. Hidden items, bursts and shared albums are left out. Shots
/// the owner picked from a burst are photos of their own in Photos, so they count. Everything runs on this
/// iPhone and off the main thread.
enum DuplicateScanner {
    struct Findings: Sendable {
        let groups: [CopyGroup]
        let checkedCount: Int
        /// Items that couldn't be compared, usually because the original is only in iCloud.
        let unreadableCount: Int
    }

    /// Where a scan is.
    enum Progress: Sendable {
        /// Listing the library.
        case starting
        /// Looking at items one by one.
        case reading(done: Int, total: Int)
        /// Comparing every item with every other.
        case grouping
        /// Checking the likely copies. `share` is the part that is done, from 0 to 1.
        case confirming(count: Int, share: Double)
    }

    /// Returns nil when cancelled. What was read by then is kept, so the next scan is shorter.
    static func scan(
        _ kind: CleanupKind,
        favorites: Set<String>,
        collected: Set<String>,
        report: @escaping @MainActor @Sendable (Progress) -> Void
    ) async -> Findings? {
        let scan = Scan(favorites: favorites, filed: albumMembers().union(collected), report: report)
        let findings = switch kind {
        case .duplicates: await scan.findDuplicates()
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
        CopyHandover.ownAlbums().reduce(into: []) { $0.formUnion(members(of: $1)) }
    }

    /// Photos that have a RAW file.
    fileprivate static func rawPhotos() -> Set<String> {
        var ids = Set<String>()
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil)
            .enumerateObjects { album, _, _ in ids.formUnion(members(of: album)) }
        return ids
    }

    private static func members(of album: PHAssetCollection) -> Set<String> {
        var ids = Set<String>()
        MediaFetch.collection(album).enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
        return ids
    }
}

extension PHAsset {
    /// When the item last changed, or 0 when iOS doesn't say.
    var changeStamp: Double { modificationDate?.timeIntervalSince1970 ?? 0 }

    /// Whether a photo has more to it than a still: a Live Photo, also one set to Loop or Bounce, or an
    /// animated picture.
    fileprivate var moves: Bool {
        mediaSubtypes.contains(.photoLive) || playbackStyle == .imageAnimated || playbackStyle == .videoLooping
    }
}

/// The state of one scan. It is used by one task from start to end. It tells items apart by their
/// position in `items`.
private final class Scan {
    private(set) var cache = ScanCacheFile.load()
    private let library: PHFetchResult<PHAsset>
    private let items: [Item]
    private let report: @MainActor @Sendable (DuplicateScanner.Progress) -> Void

    private var looks: [Int: PictureLook] = [:]
    private var openings: [Int: String] = [:]
    private var contents: [Int: ContentReader.Content] = [:]

    private struct Item {
        /// Position in `library`. Holding tens of thousands of assets would take far more memory.
        let index: Int
        let shape: Shape
        let duration: Double
        let copy: CopyCandidate
    }

    private struct Shape: Hashable {
        let isVideo: Bool
        let width: Int
        let height: Int
    }

    /// Items that may be copies of each other.
    private struct Cluster {
        let members: [Int]
        /// False when the members only share their kind and size. Then just their files can tell.
        let looksAlike: Bool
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
            if asset.moves { worth.insert(.motion) }
            // Only whether there is a place, never which.
            if asset.location != nil { worth.insert(.location) }
            items.append(Item(
                index: index,
                shape: Shape(isVideo: asset.mediaType == .video, width: asset.pixelWidth, height: asset.pixelHeight),
                duration: asset.duration,
                copy: CopyCandidate(
                    id: id,
                    isVideo: asset.mediaType == .video,
                    date: asset.creationDate?.timeIntervalSince1970,
                    stamp: asset.changeStamp,
                    pixelCount: asset.pixelWidth * asset.pixelHeight,
                    worth: worth
                )
            ))
        }
        self.items = items
        cache.keepOnly(Set(items.map(\.copy.id)))
    }

    // MARK: Duplicates

    /// Narrows the library down in steps, so few files are read in full:
    ///
    /// 1. A small look at every item finds likely copies. They look almost the same in any size.
    /// 2. Likely copies of one size that start with the same bytes are read in full. The same content
    ///    makes them identical.
    /// 3. A closer look tells the other copies from pictures that only look alike.
    func findDuplicates() async -> DuplicateScanner.Findings {
        let unseen = await readLooks(of: Array(items.indices))
        await report(.grouping)
        let clusters = likelyCopies(unseen: unseen)
        let likely = clusters.flatMap(\.members)
        guard !likely.isEmpty else {
            return DuplicateScanner.Findings(groups: [], checkedCount: items.count, unreadableCount: unseen.count)
        }
        func progress(_ step: Double) -> (Int, Int) -> DuplicateScanner.Progress {
            { .confirming(count: likely.count, share: (step + Double($0) / Double(max($1, 1))) / 4) }
        }

        let sameSize = clusters.flatMap { repeated($0.members) { items[$0].shape } }
        await readOpenings(of: sameSize, progress: progress(0))
        let sameOpening = clusters.flatMap { repeated($0.members) { openings[$0] } }
        await readContents(of: sameOpening, progress: progress(1))

        // What nothing can be said about: there is no preview, or neither the files nor a closer look
        // could tell.
        var unsettled = Set(unseen).union(likely).subtracting(openings.keys)
        let raw = DuplicateScanner.rawPhotos()
        var groups: [CopyGroup] = []
        let total = clusters.reduce(0) { $0 + (needsDetails($1) ? $1.members.count : 0) }
        var seen = 0
        // A closer look takes 17 KB, so only those of some clusters are kept at a time.
        for batch in batches(of: clusters, upTo: 400) {
            let positions = batch.filter(needsDetails).flatMap(\.members)
            let details = await readDetails(of: positions) { done, _ in progress(2)(seen + done, total) }
            let frames = await readFrames(of: batch.filter(needsFrames).map(\.members))
            seen += positions.count
            unsettled.subtract(details.keys)
            for cluster in batch {
                let copies = cluster.members.map { position in
                    let item = items[position]
                    var copy = item.copy
                    copy.content = contents[position]?.hash
                    copy.worth.formUnion(extras(library.object(at: item.index), raw: raw))
                    return LikelyCopy(
                        item: copy, detail: details[position], duration: item.duration, frames: frames[position] ?? []
                    )
                }
                groups += CopyGrouping.duplicates(copies, isCancelled: { Task.isCancelled }) ?? []
            }
        }

        // The review shows what each copy takes up.
        let positions = Dictionary(uniqueKeysWithValues: likely.map { (items[$0].copy.id, $0) })
        let found = groups.flatMap { $0.copies.compactMap { positions[$0.id] } }
        await readContents(of: found, progress: progress(3))
        let sizes = Dictionary(uniqueKeysWithValues: found.compactMap { position in
            contents[position].map { (items[position].copy.id, $0.byteCount) }
        })
        unsettled.subtract(found)
        return DuplicateScanner.Findings(
            groups: CopyGrouping.measured(groups, sizes: sizes),
            checkedCount: items.count,
            unreadableCount: unsettled.count
        )
    }

    /// Looks can't tell plain pictures apart, or those without a preview. So for these, every other one
    /// of the same kind and size is a likely copy.
    private func likelyCopies(unseen: [Int]) -> [Cluster] {
        var clusters: [Cluster] = []
        for isVideo in [false, true] {
            let clear = items.indices.filter { position in
                items[position].shape.isVideo == isVideo && looks[position].map { !$0.isPlain } ?? false
            }
            let alike = CopyGrouping.likelyCopies(
                clear.compactMap { looks[$0] }, isCancelled: { Task.isCancelled }
            )
            clusters += (alike ?? []).map { Cluster(members: $0.map { clear[$0] }, looksAlike: true) }
        }
        let unclear = items.indices.filter { looks[$0]?.isPlain ?? false } + unseen
        clusters += Dictionary(grouping: unclear) { items[$0].shape }.values
            .filter { $0.count > 1 }
            .map { Cluster(members: $0, looksAlike: false) }
        return clusters
    }

    /// What there is to a likely copy that a larger picture doesn't have.
    private func extras(_ asset: PHAsset, raw: Set<String>) -> CopyWorth {
        var extras: CopyWorth = []
        if asset.hasAdjustments { extras.insert(.edits) }
        if asset.mediaSubtypes.contains(.photoDepthEffect) { extras.insert(.depth) }
        if raw.contains(asset.localIdentifier) { extras.insert(.raw) }
        return extras
    }

    /// Whether a closer look can add to what the files say. Of more than 10,000 shots of one view, as for a
    /// time lapse, it would take too much time and memory.
    private func needsDetails(_ cluster: Cluster) -> Bool {
        guard cluster.looksAlike, cluster.members.count <= 10_000 else { return false }
        return Set(cluster.members.map { contents[$0]?.hash ?? "\($0)" }).count > 1
    }

    /// Whether frames from the middle of a cluster's videos can tell more: whether a video of the same size
    /// is a copy, and whether one of another size only starts the same. A camera that always films one
    /// spot can make hundreds that start alike; reading all of them would take long, so those keep the rule
    /// that a copy has another size.
    private func needsFrames(_ cluster: Cluster) -> Bool {
        items[cluster.members[0]].shape.isVideo && cluster.members.count <= 100 && needsDetails(cluster)
    }

    /// Clusters in portions of about `count` items.
    private func batches(of clusters: [Cluster], upTo count: Int) -> [[Cluster]] {
        var batches: [[Cluster]] = []
        var size = count
        for cluster in clusters {
            if size >= count {
                batches.append([])
                size = 0
            }
            batches[batches.count - 1].append(cluster)
            size += cluster.members.count
        }
        return batches
    }

    /// The positions that share a key with at least one other. Those without a key are left out.
    private func repeated<Key: Hashable>(_ positions: [Int], by key: (Int) -> Key?) -> [Int] {
        let keys = positions.map(key)
        let counts = keys.reduce(into: [Key: Int]()) { counts, key in
            if let key { counts[key, default: 0] += 1 }
        }
        return zip(positions, keys).compactMap { position, key in
            guard let key, counts[key, default: 0] > 1 else { return nil }
            return position
        }
    }

    // MARK: Similar photos

    /// Finds photos that look alike, and photos that are one photo edited: recolored, cropped, mirrored or
    /// turned. Looks suggest the edits, and a closer look of just those photos decides.
    ///
    /// Videos are compared with videos only: first by how they start, and then those that start alike by
    /// the frame in their middle.
    func findSimilar() async -> DuplicateScanner.Findings {
        let unseen = await readLooks(of: Array(items.indices))
        await report(.grouping)
        let listed = items.indices.filter { !items[$0].shape.isVideo }.compactMap { position in
            looks[position].map { (position, $0) }
        }
        let candidates = listed.map { (item: items[$0.0].copy, look: $0.1) }
        let possible = CopyGrouping.possibleEdits(candidates, isCancelled: { Task.isCancelled }) ?? []
        let edits = await confirm(possible, positions: listed.map(\.0), aspects: listed.map(\.1.aspect))
        let grouped = CopyGrouping.similar(candidates, edits: edits, isCancelled: { Task.isCancelled }) ?? []
        let photoGroups = await withSharpest(grouped)
        let (videoGroups, unframed) = await similarVideos()
        return DuplicateScanner.Findings(
            groups: CopyGrouping.sorted(photoGroups + videoGroups),
            checkedCount: items.count,
            unreadableCount: unseen.count + unframed
        )
    }

    /// Suggests keeping the clearly sharpest of several tries, and marks the sharpest and those clearly less
    /// sharp. Only the photos in groups are measured.
    private func withSharpest(_ groups: [CopyGroup]) async -> [CopyGroup] {
        guard !groups.isEmpty, !Task.isCancelled else { return groups }
        let positions = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].copy.id, $0) })
        let members = groups.flatMap { $0.copies.compactMap { positions[$0.id] } }
        let sharpness = await readSharpness(of: members)
        let byID = Dictionary(uniqueKeysWithValues: sharpness.map { (items[$0.key].copy.id, $0.value) })
        let looksByID = Dictionary(uniqueKeysWithValues: members.compactMap { position in
            looks[position].map { (items[position].copy.id, $0) }
        })
        return CopyGrouping.preferringSharpest(groups, sharpness: byID, looks: looksByID)
    }

    /// Groups of videos that start alike and are alike in the middle too, or of which one is the other
    /// with its end cut off, and how many videos that start like another couldn't be read.
    private func similarVideos() async -> ([CopyGroup], Int) {
        let videos = items.indices.filter { items[$0].shape.isVideo }.compactMap { position in
            looks[position].map { (position, $0) }
        }
        let starts = CopyGrouping.similar(videos.map { (item: items[$0.0].copy, look: $0.1) }) ?? []
        let started = Set(starts.flatMap { $0.copies.map(\.id) })
        let involved = videos.filter { started.contains(items[$0.0].copy.id) }
        guard !involved.isEmpty, !Task.isCancelled else { return ([], 0) }
        let middles = await readMiddles(of: involved.map(\.0))
        let framed = involved.compactMap { position, look in middles[position].map { (position, look, $0) } }
        let candidates = framed.map { (item: items[$0.0].copy, look: $0.1) }
        let groups = CopyGrouping.similar(candidates, middles: framed.map(\.2), isCancelled: { Task.isCancelled }) ?? []

        // Shortened copies: their middles differ, so frames at the same times of both are compared.
        let place = Dictionary(uniqueKeysWithValues: framed.enumerated().map { (items[$0.element.0].copy.id, $0.offset) })
        let possible = CopyGrouping.possibleTrims(
            starts.map { $0.copies.compactMap { place[$0.id] } },
            durations: framed.map { items[$0.0].duration },
            together: groups.map { $0.copies.compactMap { place[$0.id] } }
        )
        guard !possible.isEmpty, !Task.isCancelled else { return (groups, involved.count - framed.count) }
        let frames = await readFrameLooks(possible.flatMap { trim in
            [(framed[trim.shorter].0, trim.times), (framed[trim.longer].0, trim.times)]
        })
        let trims = possible.filter { trim in
            guard let shorter = frames[framed[trim.shorter].0], let longer = frames[framed[trim.longer].0] else { return false }
            return CopyGrouping.isTrim(shorter: trim.times.compactMap { shorter[$0] }, longer: trim.times.compactMap { longer[$0] })
        }
        guard !trims.isEmpty else { return (groups, involved.count - framed.count) }
        let regrouped = CopyGrouping.similar(
            candidates, trims: trims, middles: framed.map(\.2), isCancelled: { Task.isCancelled }
        )
        return (regrouped ?? groups, involved.count - framed.count)
    }

    /// Looks of videos at the given times, by position and time. A video that several others may be a
    /// shortened copy of, or that is one of several, is read once at all of their times. Videos that can't
    /// be read are left out.
    private func readFrameLooks(_ wanted: [(position: Int, times: [Double])]) async -> [Int: [Double: PictureLook]] {
        var timesByID: [String: [Double]] = [:]
        var positions: [Int] = []
        for (position, times) in wanted {
            let id = items[position].copy.id
            if timesByID[id] == nil { positions.append(position) }
            timesByID[id, default: []].append(contentsOf: times)
        }
        let sortedTimes = timesByID.mapValues { Array(Set($0)).sorted() }
        var found: [Int: [Double: PictureLook]] = [:]
        _ = await read(positions, progress: { _, _ in .confirming(count: 0, share: 1) }, reportsProgress: false) { _, _ in
            false
        } work: { asset in
            guard let at = sortedTimes[asset.localIdentifier],
                  let looks = await PictureSampler.frameLooks(of: asset, at: at)
            else { throw CocoaError(.fileReadUnknown) }
            return Dictionary(uniqueKeysWithValues: zip(at, looks))
        } remember: { looks, position in
            found[position] = looks
            return nil
        }
        return found
    }

    /// Takes closer looks of the photos in possible edits and keeps the edits they confirm. `positions` and
    /// `aspects` belong to the places the edits name. A closer look takes 17 KB, so they are read for some hundreds of
    /// edits at a time and let go once no later edit needs them.
    private func confirm(_ possible: [PossibleEdit], positions: [Int], aspects: [Double]) async -> [PossibleEdit] {
        let total = Set(possible.flatMap { [$0.first, $0.second] }).count
        guard total > 0 else { return [] }
        var lastUse: [Int: Int] = [:]
        for (index, edit) in possible.enumerated() {
            lastUse[edit.first] = index
            lastUse[edit.second] = index
        }
        var details: [Int: PictureDetail] = [:]
        var tried = Set<Int>()
        var confirmed: [PossibleEdit] = []
        var start = 0
        while start < possible.count, !Task.isCancelled {
            let batch = Array(possible[start..<min(start + 300, possible.count)])
            let needed = Set(batch.flatMap { [$0.first, $0.second] }).subtracting(tried).sorted()
            let done = tried.count
            let read = await readDetails(of: needed.map { positions[$0] }) { finished, _ in
                .confirming(count: total, share: Double(done + finished) / Double(total))
            }
            tried.formUnion(needed)
            for place in needed {
                details[place] = read[positions[place]]
            }
            let batchAspects = Dictionary(uniqueKeysWithValues: Set(batch.flatMap { [$0.first, $0.second] }).map { ($0, aspects[$0]) })
            confirmed += CopyGrouping.confirmedEdits(batch, details: details, aspects: batchAspects, isCancelled: { Task.isCancelled }) ?? []
            start += batch.count
            details = details.filter { (lastUse[$0.key] ?? -1) >= start }
        }
        return confirmed
    }

    // MARK: Reading

    /// Returns the items this iPhone has no preview of.
    private func readLooks(of positions: [Int]) async -> [Int] {
        await read(positions, progress: DuplicateScanner.Progress.reading) { entry, position in
            looks[position] = entry.look
            return entry.look != nil
        } work: { asset in
            guard let look = PictureSampler.look(of: asset) else { throw CocoaError(.fileReadUnknown) }
            return look
        } remember: { look, position in
            looks[position] = look
            return { $0.look = look }
        }
    }

    private func readOpenings(of positions: [Int], progress: (Int, Int) -> DuplicateScanner.Progress) async {
        _ = await read(positions, progress: progress) { entry, position in
            openings[position] = entry.opening
            return entry.opening != nil
        } work: { asset in
            try await ContentReader.opening(of: asset)
        } remember: { opening, position in
            openings[position] = opening
            return { $0.opening = opening }
        }
    }

    private func readContents(of positions: [Int], progress: (Int, Int) -> DuplicateScanner.Progress) async {
        _ = await read(positions, progress: progress) { entry, position in
            if let hash = entry.content, let byteCount = entry.byteCount {
                contents[position] = ContentReader.Content(hash: hash, byteCount: byteCount)
            }
            return contents[position] != nil
        } work: { asset in
            try await ContentReader.content(of: asset)
        } remember: { content, position in
            contents[position] = content
            return {
                $0.content = content.hash
                $0.byteCount = content.byteCount
            }
        }
    }

    private func readDetails(
        of positions: [Int], progress: (Int, Int) -> DuplicateScanner.Progress
    ) async -> [Int: PictureDetail] {
        var details: [Int: PictureDetail] = [:]
        _ = await read(positions, progress: progress) { _, _ in
            false
        } work: { asset in
            guard let detail = PictureSampler.detail(of: asset) else { throw CocoaError(.fileReadUnknown) }
            return detail
        } remember: { detail, position in
            details[position] = detail
            return nil
        }
        return details
    }

    /// Frames from the middle of the videos in each cluster, read at the same times for likely copies.
    private func readFrames(of clusters: [[Int]]) async -> [Int: [PictureDetail]] {
        var times: [String: [Double]] = [:]
        for cluster in clusters {
            let found = LikelyCopy.frameTimes(durations: cluster.map { items[$0].duration })
            for (position, frameTimes) in zip(cluster, found) {
                times[items[position].copy.id] = frameTimes
            }
        }
        let wanted = times
        var frames: [Int: [PictureDetail]] = [:]
        _ = await read(clusters.flatMap { $0 }, progress: { _, _ in .confirming(count: 0, share: 1) }, reportsProgress: false) { _, _ in
            false
        } work: { asset in
            guard let at = wanted[asset.localIdentifier],
                  let details = await PictureSampler.frameDetails(of: asset, at: at)
            else { throw CocoaError(.fileReadUnknown) }
            return details
        } remember: { details, position in
            frames[position] = details
            return nil
        }
        return frames
    }

    private func readSharpness(of positions: [Int]) async -> [Int: Double] {
        var found: [Int: Double] = [:]
        _ = await read(positions, progress: { done, total in
            .confirming(count: total, share: Double(done) / Double(max(total, 1)))
        }) { entry, position in
            found[position] = entry.sharpness
            return entry.sharpness != nil
        } work: { asset in
            guard let sharpness = PictureSampler.sharpness(of: asset) else { throw CocoaError(.fileReadUnknown) }
            return sharpness
        } remember: { sharpness, position in
            found[position] = sharpness
            return { $0.sharpness = sharpness }
        }
        return found
    }

    /// Looks of the frame in the middle of each video.
    private func readMiddles(of positions: [Int]) async -> [Int: PictureLook] {
        var middles: [Int: PictureLook] = [:]
        _ = await read(positions, progress: { done, total in
            .confirming(count: total, share: Double(done) / Double(max(total, 1)))
        }) { _, _ in
            false
        } work: { asset in
            guard let look = await PictureSampler.middleLook(of: asset) else { throw CocoaError(.fileReadUnknown) }
            return look
        } remember: { look, position in
            middles[position] = look
            return nil
        }
        return middles
    }

    /// How many items are read at a time. Much of PhotoKit only answers while a thread waits for it, and the
    /// whole app shares one thread per core for such work, so this always leaves at least one free.
    private static let readers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// Reads items, a few at a time, and returns the ones that couldn't be read.
    ///
    /// `recall` takes what earlier scans know and says whether that was enough. `remember` takes what
    /// was read and returns what to add to the cache. Items iOS won't let Gallery delete are skipped:
    /// there is nothing to decide about them.
    private func read<Output: Sendable>(
        _ positions: [Int],
        progress: (Int, Int) -> DuplicateScanner.Progress,
        reportsProgress: Bool = true,
        recall: (ScanCache.Entry, Int) -> Bool,
        work: @escaping @Sendable (PHAsset) async throws -> Output,
        remember: (Output, Int) -> ((inout ScanCache.Entry) -> Void)?
    ) async -> [Int] {
        let waiting = positions.filter { position in
            let copy = items[position].copy
            guard let entry = cache.entry(for: copy.id, stamp: copy.stamp) else { return true }
            return !recall(entry, position)
        }
        var done = positions.count - waiting.count
        var unreadable: [Int] = []
        if reportsProgress {
            await report(progress(done, positions.count))
        }
        var nextReport = ContinuousClock.now
        // iOS may end Gallery while it is in the background, and a first scan can take many minutes.
        var nextSave = ContinuousClock.now + .seconds(60)

        await withTaskGroup(of: (Int, Output?).self) { group in
            var next = 0
            func startNext(_ group: inout TaskGroup<(Int, Output?)>) {
                while next < waiting.count, !Task.isCancelled {
                    let position = waiting[next]
                    next += 1
                    let asset = library.object(at: items[position].index)
                    if asset.canPerform(.delete) {
                        group.addTask { (position, try? await work(asset)) }
                        return
                    }
                    done += 1
                }
            }
            for _ in 0..<Self.readers {
                startNext(&group)
            }
            while let (position, output) = await group.next() {
                done += 1
                if let output {
                    if let addition = remember(output, position) {
                        cache.update(items[position].copy.id, stamp: items[position].copy.stamp, addition)
                    }
                } else if !Task.isCancelled {
                    unreadable.append(position)
                }
                if reportsProgress, ContinuousClock.now >= nextReport {
                    nextReport = .now + .milliseconds(100)
                    await report(progress(done, positions.count))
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
