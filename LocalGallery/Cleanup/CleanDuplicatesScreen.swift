import GalleryCore
import Photos
import SwiftUI
import UIKit

/// Navigation value for Clean Duplicates.
struct CleanDuplicatesRoute: Hashable {}

/// Finds copies, shows them side by side and deletes the ones the owner selects.
///
/// Identical copies start selected, because nothing in the picture is lost. Similar photos start
/// unselected: each one is a different photo until the owner says otherwise.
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
            ScanChooser(isLimited: library.access == .limited, start: cleaner.start)
        case .scanning(let progress):
            ScanProgress(progress: progress, cancel: cleaner.stop)
        case .reviewing(let checkedCount, let unreadableCount, let foundSome):
            if cleaner.review.groups.isEmpty {
                MessageScreen(
                    symbol: "checkmark.circle",
                    title: foundSome ? "Nothing left to review" : emptyTitle,
                    message: [
                        foundSome ? nil : "Gallery checked \(checkedCount.formatted()) \(cleaner.kind == .similar ? "photos" : "photos and videos").",
                        Self.unreadableNote(unreadableCount, kind: cleaner.kind),
                    ].compactMap { $0 }.joined(separator: " "),
                    actionTitle: "Scan Again",
                    action: { cleaner.start(cleaner.kind) },
                    secondActionTitle: "Choose Another Scan",
                    secondAction: cleaner.stop
                )
            } else {
                reviewList(unreadableCount)
            }
        }
    }

    private var emptyTitle: String {
        cleaner.kind == .similar ? "No similar photos found" : "No identical copies found"
    }

    private static func unreadableNote(_ count: Int, kind: DuplicateKind) -> String? {
        guard count > 0 else { return nil }
        let items = count == 1 ? "1 item" : "\(count.formatted()) items"
        return kind == .similar
            ? "\(items) couldn't be checked, because this iPhone has no preview of them."
            : "\(items) couldn't be checked. Their originals may be only in iCloud, and Gallery doesn't download them. Similar Photos can still compare most photos."
    }

    // MARK: Review

    private func reviewList(_ unreadableCount: Int) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary)
                    Text("Deleted items also leave their albums in Photos. The one you keep takes their place in your Gallery favorites and collections.")
                    if let note = Self.unreadableNote(unreadableCount, kind: cleaner.kind) {
                        Text(note)
                    }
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
        }
        .safeAreaInset(edge: .bottom) { deleteBar }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if cleaner.kind == .identical {
                        Button("Select All Other Copies") { cleaner.setOthersMarked(true) }
                    }
                    Button("Deselect All") { cleaner.setOthersMarked(false) }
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

    private var summary: String {
        let count = cleaner.review.groups.count
        let groups = count == 1 ? "1 group" : "\(count.formatted()) groups"
        return cleaner.kind == .identical
            ? "\(groups) of identical copies. In each, one copy stays and the others are selected."
            : "\(groups) of photos that look alike. Compare them, then select the ones you don't need."
    }

    @ViewBuilder
    private var deleteBar: some View {
        let count = cleaner.review.markedCount()
        if count > 0 {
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
    let start: (DuplicateKind) -> Void

    var body: some View {
        ScrollView {
            if isLimited {
                LimitedAccessBanner()
            }
            VStack(alignment: .leading, spacing: 12) {
                choice(
                    .identical,
                    symbol: "equal.square",
                    title: "Identical Copies",
                    text: "Photos and videos whose files match exactly. The first scan reads many files, so it can take a few minutes."
                )
                choice(
                    .similar,
                    symbol: "square.on.square",
                    title: "Similar Photos",
                    text: "Photos that look alike, such as several tries at one shot. Nothing is selected until you choose."
                )
                Text("Gallery compares everything on this iPhone. Hidden items and bursts are left out, and nothing is downloaded from iCloud.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(16)
        }
    }

    private func choice(_ kind: DuplicateKind, symbol: String, title: String, text: String) -> some View {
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
            case .confirming(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("Compared \(done.formatted()) of \(total.formatted()) likely copies")
            case .grouping:
                ProgressView()
                Text("Comparing photos with each other")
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
                Text("\(group.copies.count) \(cleaner.kind == .similar ? "photos" : "copies")")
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
                    .disabled(cleaner.isDeleting)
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

    private var traits: [String?] {
        guard let asset = cleaner.assets[copy.id] else { return [] }
        return [
            copy.worth.contains(.inAlbum) ? "In an album" : nil,
            copy.worth.contains(.motion) ? "Live" : nil,
            asset.hasAdjustments ? "Edited" : nil,
        ]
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
