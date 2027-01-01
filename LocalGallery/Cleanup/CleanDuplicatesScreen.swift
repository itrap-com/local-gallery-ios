import GalleryCore
import Photos
import SwiftUI
import UIKit

/// Navigation value for Clean Duplicates.
struct CleanDuplicatesRoute: Hashable {}

/// Finds copies, shows them side by side and deletes the ones the owner selects.
///
/// Duplicates start selected when nothing is lost with them. Similar photos start unselected: each one
/// is a different photo until the owner says otherwise.
struct CleanDuplicatesScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @State private var compared: ComparedGroup?
    @State private var isOnScreen = false

    private struct ComparedGroup: Identifiable {
        let id: CopyGroup.ID
        let copies: [String]
    }

    var body: some View {
        content
            .undoToast(library.undo)
            .safeAreaInset(edge: .bottom) { deleteBar }
            .navigationTitle("Clean Duplicates")
            .navigationBarTitleDisplayMode(.inline)
            // A scan needs Gallery in front, so the screen stays on while the owner waits for it.
            .onAppear {
                isOnScreen = true
                UIApplication.shared.isIdleTimerDisabled = cleaner.isScanning
            }
            .onChange(of: cleaner.isScanning) { _, isScanning in
                // A scan that ends while the owner is elsewhere leaves this to what is open there,
                // such as a slideshow.
                if isOnScreen {
                    UIApplication.shared.isIdleTimerDisabled = isScanning
                }
            }
            .onDisappear {
                isOnScreen = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .fullScreenCover(item: $compared) { group in
                CompareScreen(group: group.id, copies: group.copies)
                    .environment(library)
                    .environment(cleaner)
            }
            .alert(
                "Clean Duplicates",
                isPresented: Binding(get: { cleaner.notice != nil }, set: { if !$0 { cleaner.notice = nil } }),
                presenting: cleaner.notice
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { text in
                Text(text)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch cleaner.phase {
        case .choosing:
            ScanChooser(
                isLimited: library.access == .limited,
                keptGroupCount: library.keptGroups.value.groups.count,
                start: cleaner.start,
                showKeptGroups: cleaner.forgetKeptGroups
            )
        case .scanning(let progress):
            ScanProgress(progress: progress, cancel: cleaner.stop)
        case .reviewing(let outcome):
            if cleaner.review.groups.isEmpty {
                MessageScreen(
                    symbol: "checkmark.circle",
                    title: outcome.foundSome ? "Nothing left to review" : emptyTitle,
                    message: ([
                        outcome.foundSome
                            ? "Deleted items take up space until they leave Recently Deleted in Photos."
                            : "Gallery checked \(outcome.checkedCount.formatted()) photos and videos.",
                    ] + notes(outcome)).joined(separator: " "),
                    actionTitle: "Scan Again",
                    action: { cleaner.start(cleaner.kind) },
                    secondActionTitle: "Choose Another Scan",
                    secondAction: cleaner.stop
                )
            } else {
                reviewList(outcome)
            }
        }
    }

    private var emptyTitle: String {
        cleaner.kind == .similar ? "No similar photos found" : "No duplicates found"
    }

    /// What a scan left out.
    private func notes(_ outcome: DuplicateCleaner.Outcome) -> [String] {
        var notes: [String] = []
        if outcome.unreadableCount > 0 {
            let items = outcome.unreadableCount == 1 ? "1 item" : "\(outcome.unreadableCount.formatted()) items"
            notes.append(cleaner.kind == .similar
                ? "\(items) couldn't be checked, because this iPhone has no preview of them, or the video is only in iCloud."
                : "\(items) couldn't be checked. Their originals may be only in iCloud, and Gallery doesn't download them.")
        }
        if outcome.keptGroupCount > 0 {
            notes.append(outcome.keptGroupCount == 1
                ? "1 group you chose to keep isn't shown."
                : "\(outcome.keptGroupCount.formatted()) groups you chose to keep aren't shown.")
        }
        return notes
    }

    // MARK: Review

    private func reviewList(_ outcome: DuplicateCleaner.Outcome) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary)
                    Text(consequences)
                    ForEach(notes(outcome), id: \.self) { Text($0) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                ForEach(cleaner.review.groups) { group in
                    CopyGroupCard(group: group) {
                        compared = ComparedGroup(id: group.id, copies: group.copies.map(\.id))
                    }
                }
            }
            .padding(16)
            .disabled(cleaner.isDeleting)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if cleaner.isDeleting {
                    ProgressView()
                        .accessibilityLabel("Deleting")
                } else {
                    Menu {
                        if cleaner.kind == .duplicates {
                            Button("Select Suggested Copies", action: cleaner.markSuggested)
                        }
                        Button("Deselect All", action: cleaner.clearMarks)
                            .disabled(cleaner.review.marked.isEmpty)
                        Divider()
                        Button("Scan Again") { cleaner.start(cleaner.kind) }
                        Button("Choose Another Scan", action: cleaner.stop)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Scan options")
                }
            }
        }
    }

    private var summary: String {
        let count = cleaner.review.groups.count
        let groups = count == 1 ? "1 group" : "\(count.formatted()) groups"
        return cleaner.kind == .duplicates
            ? "\(groups) of copies. The best one stays in each. Identical copies and smaller still photos start selected, unless they have something it lacks, such as an earlier date, a location or edits."
            : "\(groups) of photos or videos that look alike. Compare them, then select the ones you don't need."
    }

    /// What else a deletion does.
    private var consequences: String {
        let handover = library.access == .limited
            ? "The one that stays takes the others' place in your collections and favorites. With limited access, Gallery can't see your albums, so deleted items just leave them."
            : "The one that stays takes the others' place in your albums, collections and favorites."
        return handover + " Deleted items take up space until they leave Recently Deleted in Photos."
    }

    @ViewBuilder
    private var deleteBar: some View {
        let count = cleaner.review.markedCount()
        if count > 0 {
            VStack(spacing: 10) {
                if cleaner.isOverdue {
                    Text("iOS isn't done yet. If you already confirmed, keep Gallery open, because many items can take a while. If iOS never asked, close Gallery in the app switcher and open it again. iOS can't delete some RAW photos for other apps. Photos can.")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                Button(role: .destructive) {
                    Task { await cleaner.delete() }
                } label: {
                    Text("Delete \(count.formatted()) Selected\(cleaner.review.markedSize().suffix)")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.red)
                .disabled(cleaner.isDeleting)
            }
            // The list has to stay visible at the largest text sizes.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }
}

extension SizeTotal {
    /// The size in brackets, or nothing when no size is known.
    fileprivate var suffix: String {
        guard bytes > 0 else { return "" }
        let size = bytes.formatted(.byteCount(style: .file))
        return isComplete ? " (\(size))" : " (over \(size))"
    }
}

// MARK: - Before the review

private struct ScanChooser: View {
    let isLimited: Bool
    let keptGroupCount: Int
    let start: (CleanupKind) -> Void
    let showKeptGroups: () -> Void

    var body: some View {
        ScrollView {
            if isLimited {
                LimitedAccessBanner()
            }
            VStack(alignment: .leading, spacing: 12) {
                choice(
                    .duplicates,
                    symbol: "equal.square",
                    title: "Duplicates",
                    text: "Photos and videos saved more than once, including smaller copies from messages. The best one stays."
                )
                choice(
                    .similar,
                    symbol: "square.on.square",
                    title: "Similar Photos",
                    text: "Different photos that look alike, such as several tries at one shot, and edited versions: cropped, mirrored, turned or in other colors. Videos that start and go on alike too. Nothing is selected until you choose."
                )
                Text("The first scan looks at every item, so it can take a few minutes. It runs on this iPhone, and nothing is downloaded from iCloud. Hidden items and bursts are left out.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                if keptGroupCount > 0 {
                    AdaptiveRow {
                        Text(keptGroupCount == 1 ? "1 group you chose to keep is left out too." : "\(keptGroupCount.formatted()) groups you chose to keep are left out too.")
                            .foregroundStyle(.secondary)
                    } trailing: {
                        Button("Show Again", action: showKeptGroups)
                            .fontWeight(.semibold)
                    }
                    .font(.footnote)
                }
            }
            .padding(16)
        }
    }

    private func choice(_ kind: CleanupKind, symbol: String, title: String, text: String) -> some View {
        Button {
            start(kind)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 32)
                    // The symbol stays inside its column, and the text gets the room.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ScanProgress: View {
    let progress: DuplicateScanner.Progress
    let cancel: () -> Void

    var body: some View {
        FittingScreen { content }
    }

    private var content: some View {
        VStack(spacing: 16) {
            switch progress {
            case .starting:
                ProgressView()
                Text("Looking through your library")
            case .reading(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("Checked \(done.formatted()) of \(total.formatted())")
            case .grouping:
                ProgressView()
                Text("Comparing them with each other")
            case .confirming(let count, let share):
                ProgressView(value: share)
                Text("Checking \(count.formatted()) likely copies")
            }
            Text("Keep Gallery open. You can use its other tabs meanwhile.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
        .monospacedDigit()
        .padding(32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - One group

private struct CopyGroupCard: View {
    let group: CopyGroup
    let compare: () -> Void
    @Environment(DuplicateCleaner.self) private var cleaner

    var body: some View {
        let count = cleaner.review.markedCount(in: group.id)
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow {
                Text("\(group.copies.count) \(cleaner.kind == .duplicates ? "copies" : group.copies[0].isVideo ? "videos" : "photos")")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                Button("Compare", action: compare)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(group.copies) { copy in
                        CopyTile(copy: copy, group: group)
                            // Tiles grow with the text, but a whole one still fits on the screen.
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }
                }
            }
            .scrollIndicators(.hidden)
            AdaptiveRow {
                Button(count == group.others.count ? "Deselect" : "Select Others") {
                    cleaner.setOthersMarked(count != group.others.count, in: group.id)
                }
            } trailing: {
                if count > 0 {
                    Button("Delete \(count)\(cleaner.review.markedSize(in: group.id).suffix)", role: .destructive) {
                        Task { await cleaner.delete(in: group.id) }
                    }
                } else {
                    Button("Keep All") { cleaner.keepAll(in: group.id) }
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// One copy: its picture, what sets it apart, and whether it stays.
private struct CopyTile: View {
    let copy: CopyCandidate
    let group: CopyGroup
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @ScaledMetric private var side: CGFloat = 140

    var body: some View {
        let state = cleaner.review.state(of: copy.id, in: group)
        VStack(alignment: .leading, spacing: 6) {
            picture(state)
            VStack(alignment: .leading, spacing: 2) {
                line([pixelText, copy.byteCount?.formatted(.byteCount(style: .file))])
                line([dateText])
                line(traits)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            Button {
                cleaner.keep(copy.id, in: group.id)
            } label: {
                Label(state == .kept ? "Kept" : "Keep This", systemImage: state == .kept ? "checkmark.seal.fill" : "seal")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(state == .kept)
        }
        .frame(width: side)
    }

    @ViewBuilder
    private func picture(_ state: CleanupReview.CopyState) -> some View {
        Group {
            if let asset = cleaner.assets[copy.id] {
                AssetTile(
                    asset: asset,
                    imageManager: library.imageManager,
                    isFavorite: library.favorites.contains(asset),
                    isSelected: state == .kept ? nil : state == .marked
                )
            } else {
                Color.secondary.opacity(0.12)
                    .aspectRatio(1, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            if state == .kept {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.green, lineWidth: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { cleaner.toggle(copy.id, in: group.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(state))
        .accessibilityAddTraits(state == .kept ? [] : .isButton)
        .accessibilityAction { cleaner.toggle(copy.id, in: group.id) }
    }

    private func label(_ state: CleanupReview.CopyState) -> String {
        let name = cleaner.assets[copy.id]?.mediaType == .video ? "Video" : "Photo"
        return switch state {
        case .kept: "\(name), kept"
        case .marked: "\(name), selected for deletion"
        case .skipped: "\(name), not selected"
        }
    }

    /// Every tile has the same three lines, so the row keeps one height.
    private func line(_ parts: [String?]) -> some View {
        let text = parts.compactMap { $0 }.joined(separator: " · ")
        return Text(text.isEmpty ? " " : text)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityHidden(text.isEmpty)
    }

    private var pixelText: String? {
        cleaner.assets[copy.id].map { "\($0.pixelWidth) × \($0.pixelHeight)" }
    }

    private var dateText: String? {
        cleaner.assets[copy.id]?.creationDate?.formatted(date: .abbreviated, time: .shortened)
    }

    /// Of similar videos, whether this one is clearly shorter or longer than the one that stays, as a copy
    /// with its end cut off is.
    private func lengthText(of asset: PHAsset, comparedWith kept: CopyCandidate) -> String? {
        guard cleaner.kind == .similar, asset.mediaType == .video, copy.id != kept.id,
              let other = cleaner.assets[kept.id]?.duration
        else { return nil }
        if asset.duration < other - 0.25 { return "Shorter" }
        if asset.duration > other + 0.25 { return "Longer" }
        return nil
    }

    /// How it compares with the copy that stays, and what else there is to it.
    private var traits: [String?] {
        guard let asset = cleaner.assets[copy.id], let kept = group.kept else { return [] }
        let relation = cleaner.kind == .duplicates && copy.id != kept.id ? copy.relation(to: kept) : nil
        return [
            relation?.title,
            asset.mediaType == .video ? nil : group.edits[copy.id]?.title,
            lengthText(of: asset, comparedWith: kept),
            group.sharpestID == copy.id ? "Sharpest" : nil,
            group.lessSharpIDs.contains(copy.id) ? "Less sharp" : nil,
            relation != nil && copy.isOlder(than: kept) ? "Older" : nil,
            copy.worth.contains(.location) && !kept.worth.contains(.location) ? "Has location" : nil,
            copy.worth.contains(.motion) ? (asset.mediaSubtypes.contains(.photoLive) ? "Live" : "Animated") : nil,
            asset.mediaSubtypes.contains(.photoDepthEffect) ? "Portrait" : nil,
            copy.worth.contains(.raw) ? "RAW" : nil,
            asset.hasAdjustments ? "Edited" : nil,
            cleaner.review.spared.contains(copy.id) ? "Kept before" : nil,
        ]
    }
}

extension Orientation {
    /// How a similar photo was made from another: cropped or in other colors, mirrored, or turned.
    fileprivate var title: String {
        switch self {
        case .same: "Edited version"
        case .mirrored: "Mirrored"
        case .turnedLeft, .turnedRight: "Turned"
        }
    }
}

extension CopyCandidate.Relation {
    fileprivate var title: String {
        switch self {
        case .identical: "Identical"
        case .smaller: "Smaller"
        // Another file, or one that couldn't be read.
        case .sameSize: "Looks the same"
        case .larger: "Larger"
        }
    }
}

// MARK: - Compare

/// The group's copies in the full-screen viewer, with the choice at hand.
private struct CompareScreen: View {
    let group: CopyGroup.ID
    @State private var feed: MediaFeed
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner

    init(group: CopyGroup.ID, copies: [String]) {
        self.group = group
        _feed = State(initialValue: MediaFeed(showsMonths: false) { MediaFetch.identifiers(copies) })
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if feed.isLoaded {
                ViewerScreen(feed: feed, startIndex: 0, choice: choice)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .onAppear { feed.loadIfNeeded() }
        .onChange(of: library.hidden.list) { feed.reload() }
    }

    private var choice: CopyChoice {
        CopyChoice(
            state: { asset in
                guard let group = cleaner.review.groups.first(where: { $0.id == group }),
                      group.copies.contains(where: { $0.id == asset.localIdentifier })
                else { return nil }
                return cleaner.review.state(of: asset.localIdentifier, in: group)
            },
            keep: { cleaner.keep($0.localIdentifier, in: group) },
            toggle: { cleaner.toggle($0.localIdentifier, in: group) }
        )
    }
}

/// Lets the viewer show and change what happens to a copy under review.
struct CopyChoice {
    let state: (PHAsset) -> CleanupReview.CopyState?
    let keep: (PHAsset) -> Void
    let toggle: (PHAsset) -> Void
}
