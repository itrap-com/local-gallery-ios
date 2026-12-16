import GalleryCore
import Observation
import Photos

/// Runs duplicate scans and holds the review until the owner is done with it. Both survive leaving
/// the screen, so a long scan can finish while they look at something else in Gallery.
@MainActor
@Observable
final class DuplicateCleaner {
    enum Phase {
        case choosing
        case scanning(DuplicateScanner.Progress)
        case reviewing(checkedCount: Int, unreadableCount: Int, foundSome: Bool)
    }

    private(set) var kind = DuplicateKind.identical
    private(set) var phase = Phase.choosing
    private(set) var review = CleanupReview()
    /// The items behind the copies under review.
    private(set) var assets: [String: PHAsset] = [:]
    private(set) var isDeleting = false
    var notice: String?

    @ObservationIgnored private let library: PhotoLibraryModel
    @ObservationIgnored private var scan: Task<Void, Never>?
    /// Changes with every scan and every stop, so late results are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let relay = ChangeRelay()
    @ObservationIgnored private var isObserving = false

    init(library: PhotoLibraryModel) {
        self.library = library
        relay.onChange = { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(relay)
    }

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    // MARK: Scanning

    func start(_ kind: DuplicateKind) {
        if !isObserving {
            isObserving = true
            PHPhotoLibrary.shared().register(relay)
        }
        let previous = scan
        stop()
        self.kind = kind
        phase = .scanning(.starting)
        let token = generation
        let favorites = Set(library.favorites.list.ids)
        let collected = Set(library.collections.value.collections.flatMap(\.items.ids))
        scan = Task.detached(priority: .userInitiated) { [weak self] in
            // A stopped scan may still be saving what it read.
            await previous?.value
            let findings = await DuplicateScanner.scan(kind, favorites: favorites, collected: collected) { [weak self] progress in
                self?.show(progress, token: token)
            }
            guard let findings else { return }
            let ids = findings.groups.flatMap { $0.copies.map(\.id) }
            let visible = await Self.visible(ids)
            await self?.finish(findings, visible: visible, token: token)
            // Identical copies were read in full, so their sizes are known already.
            guard kind == .similar else { return }
            await DuplicateScanner.measure(ids.compactMap { visible[$0] }) { [weak self] sizes in
                self?.add(sizes, token: token)
            }
        }
    }

    /// Ends the scan or the review and goes back to the choice of scans.
    func stop() {
        generation += 1
        scan?.cancel()
        phase = .choosing
        review = CleanupReview()
        assets = [:]
    }

    /// Forgets what scans read, so the next one starts from nothing. A review stays open, but copies
    /// whose size isn't known yet won't get one.
    func clearScanData() {
        let previous = scan
        previous?.cancel()
        scan = Task.detached {
            // Anything still running saves what it read before it ends.
            await previous?.value
            DuplicateScanner.clearCache()
        }
    }

    private func show(_ progress: DuplicateScanner.Progress, token: Int) {
        guard token == generation else { return }
        phase = .scanning(progress)
    }

    private func add(_ sizes: [String: Int64], token: Int) {
        guard token == generation else { return }
        review.setSizes(sizes)
    }

    private func finish(_ findings: DuplicateScanner.Findings, visible: [String: PHAsset], token: Int) {
        guard token == generation else { return }
        review = CleanupReview(groups: findings.groups, areIdentical: kind == .identical)
        phase = .reviewing(
            checkedCount: findings.checkedCount,
            unreadableCount: findings.unreadableCount,
            foundSome: !findings.groups.isEmpty
        )
        // Something may have been deleted or hidden while the scan ran, or since that was looked up.
        show(visible)
        refresh()
    }

    // MARK: Library changes

    /// Drops copies that were deleted or hidden somewhere else.
    func refresh() {
        guard case .reviewing = phase, !review.groups.isEmpty else { return }
        let ids = review.groups.flatMap { $0.copies.map(\.id) }
        let token = generation
        Task {
            let visible = await Self.visible(ids)
            if token == generation {
                show(visible)
            }
        }
    }

    private func show(_ visible: [String: PHAsset]) {
        let ids = review.groups.flatMap { $0.copies.map(\.id) }
        review.forget(Set(ids.filter { visible[$0] == nil }))
        assets = visible
    }

    nonisolated private static func visible(_ ids: [String]) async -> [String: PHAsset] {
        await Task.detached(priority: .userInitiated) {
            var assets: [String: PHAsset] = [:]
            MediaFetch.identifiers(ids).enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
            return assets
        }.value
    }

    // MARK: Choosing

    func keep(_ id: String, in group: CopyGroup.ID) {
        review.keep(id, in: group)
    }

    func toggle(_ id: String, in group: CopyGroup.ID) {
        review.toggle(id, in: group)
    }

    func setOthersMarked(_ isMarked: Bool, in group: CopyGroup.ID? = nil) {
        review.setOthersMarked(isMarked, in: group)
    }

    // MARK: Deleting

    /// Deletes the selected copies of one group, or of all of them, through the iOS confirmation.
    ///
    /// The library is read again first. A group whose kept copy is gone, or in which something
    /// changed since the scan, is left alone: its items may not be copies of each other any more.
    func delete(in group: CopyGroup.ID? = nil) async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        let groups = review.groups.filter { group == nil || $0.id == group }
        let visible = await Self.visible(groups.flatMap { $0.copies.map(\.id) })
        let plan = review.plan(for: group, stamps: visible.mapValues(\.changeStamp))
        do {
            if !plan.deletions.isEmpty {
                guard try await library.delete(
                    plan.deletions.compactMap { visible[$0] }, keptCopies: plan.keptCopies
                ) else { return }
                review.forget(Set(plan.deletions))
            }
            if plan.changedGroups > 0 {
                notice = plan.changedGroups == 1
                    ? "One group changed after the scan, so Gallery left it alone. Scan again to review it."
                    : "\(plan.changedGroups) groups changed after the scan, so Gallery left them alone. Scan again to review them."
            }
        } catch {
            notice = "Gallery couldn't delete these copies. iOS may not allow deleting some of them."
        }
        refresh()
    }
}
