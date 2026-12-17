import Foundation
import GalleryCore
import Observation
import Photos

/// One live list of photos and videos: the whole timeline, an album, the favorites or a search.
///
/// The fetch runs off the main thread, and the result's identifiers and month sections are read
/// there too. They swap in together with the new result, so a grid never indexes past the end of a
/// stale list. The feed follows library changes until it is released.
@MainActor
@Observable
final class MediaFeed {
    typealias Fetch = @Sendable () -> PHFetchResult<PHAsset>

    private(set) var assets: PHFetchResult<PHAsset>?
    /// The identifiers of `assets`, in the same order. Reading them from a large fetch result one by
    /// one would hold up the main thread.
    private(set) var ids: [String] = []
    private(set) var sections: [TimelineSection] = []
    private(set) var isLoaded = false

    /// Whether the grid shows month headers. Album and search grids are still sorted by date.
    let showsMonths: Bool

    @ObservationIgnored private var fetch: Fetch
    @ObservationIgnored private var groupsByChange: Bool
    @ObservationIgnored private var generation = 0
    /// The generation on screen. It is behind `generation` while a fetch is running.
    @ObservationIgnored private var finished = 0
    /// The library changed while a fetch was running.
    @ObservationIgnored private var missedChange = false
    private let relay = ChangeRelay()
    @ObservationIgnored private var isObserving = false

    /// With `groupsByChange`, months come from when an item last changed instead of when it was
    /// taken. The fetch has to sort by the same date.
    init(showsMonths: Bool = true, groupsByChange: Bool = false, fetch: @escaping Fetch) {
        self.showsMonths = showsMonths
        self.groupsByChange = groupsByChange
        self.fetch = fetch
        relay.onChange = { [weak self] change in
            Task { @MainActor in
                self?.apply(change)
            }
        }
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(relay)
    }

    /// Loads the first time it is called; later calls do nothing.
    func loadIfNeeded() {
        if assets == nil, generation == 0 {
            reload()
        }
    }

    /// Fetches again, for example after access changed or the query did.
    func reload() {
        // Registered on first use, not in init: SwiftUI may create and discard feeds while it
        // rebuilds views, and those should cost nothing.
        if !isObserving {
            isObserving = true
            PHPhotoLibrary.shared().register(relay)
        }
        let fetch = self.fetch
        run { fetch() }
    }

    /// Replaces the query and fetches with it.
    func update(groupsByChange: Bool = false, _ fetch: @escaping Fetch) {
        self.groupsByChange = groupsByChange
        self.fetch = fetch
        reload()
    }

    private func apply(_ change: PHChange) {
        // The running fetch may have read the library before this change. Updating the list on screen
        // instead would drop that fetch, and with it whatever it was for, such as leaving out an item
        // that was just hidden. So one more fetch follows it.
        guard finished == generation else {
            missedChange = true
            return
        }
        guard let current = assets, let details = change.changeDetails(for: current) else { return }
        let next = details.fetchResultAfterChanges
        run { next }
    }

    private func run(_ produce: @escaping @Sendable () -> PHFetchResult<PHAsset>) {
        generation += 1
        missedChange = false
        let token = generation
        let calendar = Calendar.current
        let grouped = showsMonths
        let groupsByChange = groupsByChange
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = produce()
            var ids: [String] = []
            var dates: [Date?] = []
            ids.reserveCapacity(result.count)
            dates.reserveCapacity(grouped ? result.count : 0)
            result.enumerateObjects { asset, _, _ in
                ids.append(asset.localIdentifier)
                if grouped {
                    dates.append(groupsByChange ? asset.modificationDate : asset.creationDate)
                }
            }
            let sections = grouped
                ? TimelineGrouping.monthSections(dates: dates, calendar: calendar)
                : ids.isEmpty ? [] : [TimelineSection(month: nil, range: ids.indices)]
            await self?.finish(result, ids: ids, sections: sections, token: token)
        }
    }

    private func finish(_ result: PHFetchResult<PHAsset>, ids: [String], sections: [TimelineSection], token: Int) {
        guard token == generation else { return }
        finished = token
        assets = result
        self.ids = ids
        self.sections = sections
        isLoaded = true
        if missedChange {
            reload()
        }
    }
}

/// Forwards PhotoKit change notifications, which arrive on a background queue. The handler is set
/// once, before registration, and never changes.
final class ChangeRelay: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    var onChange: (@Sendable (PHChange) -> Void)?

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange?(changeInstance)
    }
}

/// Fetch descriptions shared by every feed: images and videos only, newest first, and never the
/// items hidden in Gallery unless the Hidden album asks for them.
enum MediaFetch {
    /// The hidden identifiers, readable from the background fetches. nil while the hidden list can't
    /// be read; then fetches return nothing rather than risk showing a hidden item.
    static let hiddenIDs = LockedIDs()

    static func options(_ extra: NSPredicate? = nil, includeHidden: Bool = false) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var predicates = [NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )]
        if let extra {
            predicates.append(extra)
        }
        if !includeHidden {
            if let hidden = hiddenIDs.get() {
                if !hidden.isEmpty {
                    predicates.append(NSPredicate(format: "NOT (localIdentifier IN %@)", Array(hidden)))
                }
            } else {
                predicates.append(NSPredicate(format: "localIdentifier IN %@", [String]()))
            }
        }
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        return options
    }

    static func library(_ query: LibraryQuery) -> PHFetchResult<PHAsset> {
        let options = options(query.predicate)
        options.sortDescriptors = [NSSortDescriptor(
            key: query.order == .recentlyChanged ? "modificationDate" : "creationDate",
            ascending: query.order == .oldestFirst
        )]
        return PHAsset.fetchAssets(with: options)
    }

    static func identifiers(_ ids: [String], includeHidden: Bool = false) -> PHFetchResult<PHAsset> {
        // Other fetches leave out what the owner hid in Photos. This one doesn't, unless it is asked.
        let shown = includeHidden ? nil : NSPredicate(format: "isHidden == NO")
        return PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options(shown, includeHidden: includeHidden))
    }

    static func collection(_ collection: PHAssetCollection) -> PHFetchResult<PHAsset> {
        PHAsset.fetchAssets(in: collection, options: options())
    }

    static func view(_ view: DerivedView) -> PHFetchResult<PHAsset> {
        let now = Date()
        let calendar = Calendar.current
        if let interval = view.span?.interval(now: now, calendar: calendar) {
            return PHAsset.fetchAssets(with: options(taken(in: interval)))
        }
        return identifiers(matches(in: PHAsset.fetchAssets(with: options())) {
            view.contains($0, now: now, calendar: calendar)
        })
    }

    static func taken(in interval: DateInterval) -> NSPredicate {
        NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@", interval.start as NSDate, interval.end as NSDate
        )
    }

    /// Identifiers of the items that pass a check PhotoKit can't make itself.
    static func matches(in result: PHFetchResult<PHAsset>, _ isWanted: @escaping (MediaFacts) -> Bool) -> [String] {
        var ids: [String] = []
        result.enumerateObjects { asset, _, _ in
            let facts = MediaFacts(
                date: asset.creationDate,
                isVideo: asset.mediaType == .video,
                width: asset.pixelWidth,
                height: asset.pixelHeight,
                duration: asset.duration
            )
            if isWanted(facts) {
                ids.append(asset.localIdentifier)
            }
        }
        return ids
    }
}

/// What the Library tab shows, and in which order.
struct LibraryQuery: Equatable, Sendable {
    let filter: MediaFilter
    let order: GallerySettings.Order
    let hidesScreenshots: Bool

    init(filter: MediaFilter = .all, settings: GallerySettings) {
        self.filter = filter
        order = settings.order
        hidesScreenshots = settings.hidesScreenshots
    }

    fileprivate var predicate: NSPredicate? {
        var parts: [NSPredicate] = []
        if let type = filter.predicate {
            parts.append(type)
        }
        if hidesScreenshots {
            parts.append(NSPredicate(
                format: "NOT ((mediaSubtypes & %d) != 0)", PHAssetMediaSubtype.photoScreenshot.rawValue
            ))
        }
        return parts.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }
}

/// The Library tab's type filter.
enum MediaFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case photos
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All items"
        case .photos: "Photos"
        case .videos: "Videos"
        }
    }

    var predicate: NSPredicate? {
        switch self {
        case .all: nil
        case .photos: NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos: NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }
    }
}

/// A set of identifiers shared between the main actor, which writes it, and background fetches,
/// which read it.
final class LockedIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String>?

    func get() -> Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        return ids
    }

    func set(_ new: Set<String>?) {
        lock.lock()
        ids = new
        lock.unlock()
    }
}
