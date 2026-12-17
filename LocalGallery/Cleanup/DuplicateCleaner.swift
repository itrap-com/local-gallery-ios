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
        case reviewing(Outcome)
    }

    /// What a scan came to.
    struct Outcome {
        let checkedCount: Int
        let unreadableCount: Int
        /// Groups that aren't shown, because the owner chose to keep them as they are.
        let keptGroupCount: Int
        let foundSome: Bool
    }

    private(set) var kind = CleanupKind.duplicates
    private(set) var phase = Phase.choosing
    private(set) var review = CleanupReview()
    /// The items behind the copies under review.
    private(set) var assets: [String: PHAsset] = [:]
    /// From the tap on Delete until iOS has reported back. What goes is settled then, so nothing in the
    /// review can be changed.
    private(set) var isDeleting = false
    /// iOS has taken unusually long with a deletion. It may never report back: with some RAW photos it
    /// doesn't even ask the owner, and then ignores every later change until Gallery is opened anew
    /// (https://developer.apple.com/forums/thread/806349).
    private(set) var isOverdue = false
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

    func start(_ kind: CleanupKind) {
        guard !isDeleting else { return }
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
            let visible = await Self.visible(findings.groups.flatMap { $0.copies.map(\.id) })
            let shown = await self?.finish(findings, visible: visible, token: token) ?? []
            // Duplicates were read in full, so their sizes are known already.
            guard kind == .similar else { return }
            await DuplicateScanner.measure(shown.compactMap { visible[$0] }) { [weak self] sizes in
                self?.add(sizes, token: token)
            }
        }
    }

    /// Ends the scan or the review and goes back to the choice of scans.
    func stop() {
        guard !isDeleting else { return }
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

    /// Opens the review and returns the items in it.
    private func finish(_ findings: DuplicateScanner.Findings, visible: [String: PHAsset], token: Int) -> [String] {
        guard token == generation else { return [] }
        let kept = library.keptGroups.value
        let groups = findings.groups.filter { !kept.covers($0.copies.map(\.id)) }
        review = CleanupReview(groups: groups, kind: kind, sparing: kept.ids)
        phase = .reviewing(Outcome(
            checkedCount: findings.checkedCount,
            unreadableCount: findings.unreadableCount,
            keptGroupCount: findings.groups.count - groups.count,
            foundSome: !groups.isEmpty
        ))
        // Something may have been deleted or hidden while the scan ran, or since that was looked up.
        let ids = groups.flatMap { $0.copies.map(\.id) }
        show(visible, of: ids)
        refresh()
        return ids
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
                show(visible, of: ids)
            }
        }
    }

    /// Takes over what is visible of the items that were looked up. A group that came back into the review
    /// meanwhile isn't among them, so nothing is known about it.
    private func show(_ visible: [String: PHAsset], of ids: [String]) {
        review.forget(Set(ids.filter { visible[$0] == nil }))
        var assets = assets
        for id in ids {
            assets[id] = visible[id]
        }
        self.assets = assets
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
        choose { $0.keep(id, in: group) }
    }

    func toggle(_ id: String, in group: CopyGroup.ID) {
        choose { $0.toggle(id, in: group) }
    }

    func setOthersMarked(_ isMarked: Bool, in group: CopyGroup.ID) {
        choose { $0.setOthersMarked(isMarked, in: group) }
    }

    func markSuggested() {
        choose { $0.markSuggested() }
    }

    func clearMarks() {
        choose { $0.clearMarks() }
    }

    private func choose(_ change: (inout CleanupReview) -> Void) {
        guard !isDeleting else { return }
        change(&review)
    }

    /// Keeps a group as it is. Later scans leave it out until another copy joins it.
    func keepAll(in group: CopyGroup.ID) {
        guard !isDeleting, let dismissal = review.dismiss(group) else { return }
        let before = library.keptGroups.value
        library.keptGroups.update { $0.add(dismissal.ids) }
        let token = generation
        library.undo.show("Gallery won't show this group again") { [weak self] in
            guard let self else { return }
            library.keptGroups.update { $0 = before }
            if token == generation {
                review.restore(dismissal)
                refresh()
            }
        }
    }

    /// Lets the next scan show every group again.
    func forgetKeptGroups() {
        let before = library.keptGroups.value
        library.keptGroups.update { $0 = KeptGroups() }
        library.undo.show("The next scan shows them again") { [library] in
            library.keptGroups.update { $0 = before }
        }
    }

    // MARK: Deleting

    /// Deletes the selected copies of one group, or of all of them, through the iOS confirmation. The
    /// copies that stay take over the others' albums and favorites.
    ///
    /// The library is read again first. A group whose kept copy is gone, or in which something
    /// changed since the scan, is left alone: its items may not be copies of each other any more.
    func delete(in group: CopyGroup.ID? = nil) async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }

        // Going through many albums takes time, and the kept copy may disappear meanwhile. So iOS is only
        // asked once another look at the library leads to the same plan.
        var plan = CleanupPlan()
        var handover: CopyHandover?
        var visible: [String: PHAsset]
        while true {
            let groups = review.groups.filter { group == nil || $0.id == group }
            let assets = await Self.visible(groups.flatMap { $0.copies.map(\.id) })
            let latest = review.plan(for: group, stamps: assets.mapValues(\.changeStamp))
            visible = assets
            if latest == plan { break }
            plan = latest
            handover = await Task.detached(priority: .userInitiated) { CopyHandover(latest, assets: assets) }.value
        }

        let patience = Task { [weak self] in
            // The owner may need this long to decide, too. Then iOS's question covers the screen.
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled {
                self?.isOverdue = true
            }
        }
        defer {
            patience.cancel()
            isOverdue = false
        }
        do {
            if !plan.deletions.isEmpty {
                guard try await library.delete(
                    plan.deletions.compactMap { visible[$0] }, keptCopies: plan.keptCopies, handover: handover
                ) else { return }
                review.forget(Set(plan.deletions))
                let changed = await Self.visible(handover?.changedIDs ?? [])
                review.restamp(changed.mapValues(\.changeStamp))
            }
            if plan.changedGroups > 0 {
                notice = plan.changedGroups == 1
                    ? "One group changed after the scan, so Gallery left it alone. Scan again to review it."
                    : "\(plan.changedGroups) groups changed after the scan, so Gallery left them alone. Scan again to review them."
            }
        } catch {
            notice = "Gallery couldn't delete these items. iOS may not allow deleting some of them."
        }
        refresh()
    }
}
