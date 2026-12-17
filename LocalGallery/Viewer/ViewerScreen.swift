import GalleryCore
import Photos
import SwiftUI

/// The photo the editor opens on.
struct EditTarget: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// An item and the version of it on screen. PhotoKit counts an item as equal to itself before an edit,
/// so it takes the version to tell that something changed.
private struct ShownItem: Equatable {
    let asset: PHAsset
    let version: AssetVersion

    init(_ asset: PHAsset) {
        self.asset = asset
        version = asset.version
    }
}

/// Identifies which timeline item the viewer opens on.
struct ViewerStart: Identifiable {
    let index: Int
    var id: Int { index }
}

/// The full-screen viewer: swipe sideways between items, pinch or double-tap to zoom, swipe down
/// or tap Close to return. Tapping a photo hides or shows the controls.
///
/// It reads the same feed as the grid it was opened from. When the library changes while it is open, it
/// stays on the same item; if that item is gone it shows its neighbour, and it closes when nothing
/// visible is left.
struct ViewerScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let feed: MediaFeed

    @State private var position: Int?
    @State private var shown: ShownItem?
    @State private var showsChrome = true
    @State private var isZoomed = false
    /// How far the buttons reach up from the bottom safe area. Notes and the undo offer go above them.
    @State private var controlsHeight: CGFloat = 52
    @State private var dismissProgress = 0.0
    @State private var showsDetails = false
    @State private var actions = MediaActions()
    @State private var editing: EditTarget?
    @State private var filing: FilingRequest?
    @State private var slideshow: SlideshowStart?
    private let startIndex: Int
    /// Set while the owner compares copies in Clean Duplicates.
    private let choice: CopyChoice?

    init(feed: MediaFeed, startIndex: Int, choice: CopyChoice? = nil) {
        self.feed = feed
        self.startIndex = startIndex
        self.choice = choice
        _position = State(initialValue: startIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let assets = feed.assets, assets.count > 0 {
                pager(assets)
            }
            chrome
                .opacity(showsChrome ? 1 - dismissProgress : 0)
                .allowsHitTesting(showsChrome)
                .animation(.easeOut(duration: 0.2), value: showsChrome)
        }
        .undoToast(library.undo, bottomPadding: controlsHeight + 12)
        .statusBarHidden(!showsChrome)
        .persistentSystemOverlays(showsChrome ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showsDetails) {
            if let currentAsset {
                DetailsSheet(asset: currentAsset)
                    .presentationDetents([.medium, .large])
            }
        }
        .mediaActions(actions)
        .fullScreenCover(item: $editing) { target in
            EditorScreen(asset: target.asset)
        }
        .sheet(item: $filing) { request in
            CollectionPicker(ids: request.ids)
                .environment(library)
        }
        .fullScreenCover(item: $slideshow) { start in
            SlideshowScreen(start: start)
                .environment(library)
        }
        .onAppear { follow(feed.assets) }
        .onChange(of: feed.assets) { _, assets in follow(assets) }
        .onChange(of: position) { _, index in
            isZoomed = false
            if let index, let assets = feed.assets, index < assets.count {
                shown = ShownItem(assets.object(at: index))
            }
        }
        .onChange(of: shown) { _, shown in
            // The position stays the same when another item takes a deleted one's place, and when an
            // edit reloads the page. Both start at their normal size.
            isZoomed = false
            // A video page leaves taps to the player's own controls, so Close must stay visible.
            if shown?.asset.mediaType == .video {
                showsChrome = true
            }
        }
    }

    private var currentAsset: PHAsset? { shown?.asset }

    private func pager(_ assets: PHFetchResult<PHAsset>) -> some View {
        ScrollViewReader { proxy in
            pagerScroll(assets)
                // The initial scroll position isn't always honoured on first layout, so open on the
                // tapped item explicitly.
                .onAppear { proxy.scrollTo(position ?? startIndex) }
        }
    }

    private func pagerScroll(_ assets: PHFetchResult<PHAsset>) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<assets.count, id: \.self) { index in
                    page(assets.object(at: index), index: index)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .scrollDisabled(isZoomed)
        .ignoresSafeArea()
        .accessibilityAction(named: "Next item") { step(1, count: assets.count) }
        .accessibilityAction(named: "Previous item") { step(-1, count: assets.count) }
    }

    @ViewBuilder
    private func page(_ asset: PHAsset, index: Int) -> some View {
        // The page under a slideshow lets go of its player and its large picture.
        let isCurrent = index == position && slideshow == nil
        // Pages reach below the safe area, so the note has to clear the home indicator as well.
        let noteInset = controlsHeight + 44
        if asset.mediaType == .video {
            VideoPage(
                asset: asset,
                imageManager: library.imageManager,
                isCurrent: isCurrent,
                showsNote: showsChrome && isCurrent,
                noteInset: noteInset
            )
            // Pages are placed by position, so after a delete this one has to start over.
            .id(asset.version)
        } else {
            PhotoPage(
                asset: asset,
                imageManager: library.imageManager,
                isCurrent: isCurrent,
                showsNote: showsChrome && isCurrent,
                noteInset: noteInset,
                onTap: { showsChrome.toggle() },
                onZoomChange: { zoomed in
                    if isCurrent {
                        isZoomed = zoomed
                    }
                },
                onDismissProgress: { dismissProgress = $0 },
                onDismiss: { dismiss() }
            )
            // A saved edit counts as a new version, so the page reloads its images.
            .id(asset.version)
        }
    }

    private var chrome: some View {
        VStack {
            HStack(alignment: .center) {
                ChromeButton(symbol: "xmark", label: "Close") { dismiss() }
                Spacer(minLength: 12)
                if let date = currentAsset?.creationDate {
                    VStack(spacing: 2) {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.subheadline.weight(.semibold))
                        Text(date.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                    }
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    // Dark enough for small white text on a white photo.
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityElement(children: .combine)
                    // Larger text would cover the photo. Holding the date shows it large.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityShowsLargeContentViewer {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Spacer(minLength: 12)
                if choice == nil, let currentAsset {
                    moreMenu(currentAsset)
                } else {
                    // Balances the close button so the date stays centred.
                    Color.clear.frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
            if let currentAsset {
                VStack(spacing: 16) {
                    if let choice, let state = choice.state(currentAsset) {
                        choiceBar(choice, state: state, asset: currentAsset)
                    }
                    bottomBar(currentAsset)
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { controlsHeight = $0 })
            }
        }
    }

    private func moreMenu(_ asset: PHAsset) -> some View {
        Menu {
            Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
                filing = FilingRequest(ids: [asset.localIdentifier])
            }
            Button("Slideshow", systemImage: "play.square.stack") {
                if let assets = feed.assets, let position, position < assets.count {
                    // The page below goes back to its normal size while the slideshow covers it.
                    isZoomed = false
                    slideshow = SlideshowStart(assets: assets, index: position)
                }
            }
        } label: {
            ChromeIcon(symbol: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    private func choiceBar(_ choice: CopyChoice, state: CleanupReview.CopyState, asset: PHAsset) -> some View {
        HStack(spacing: 12) {
            if state == .kept {
                Label("Kept", systemImage: "checkmark.seal.fill")
                    .frame(minHeight: 44)
            } else {
                Button("Keep This") { choice.keep(asset) }
                    .frame(minHeight: 44)
                Divider()
                    .frame(height: 20)
                Button(state == .marked ? "Deselect" : "Select to Delete") { choice.toggle(asset) }
                    .frame(minHeight: 44)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .background(.ultraThinMaterial, in: Capsule())
        // Both choices have to fit next to each other.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func bottomBar(_ asset: PHAsset) -> some View {
        let isFavorite = library.favorites.contains(asset)
        let isHidden = library.hidden.contains(asset)
        return HStack {
            ShareMenu(assets: { [asset] }, actions: actions) {
                ChromeIcon(symbol: "square.and.arrow.up")
            }
            Spacer()
            ChromeButton(
                symbol: isFavorite ? "heart.fill" : "heart",
                label: isFavorite ? "Remove from favorites" : "Add to favorites"
            ) {
                library.toggleFavorites([asset.localIdentifier])
            }
            Spacer()
            if asset.mediaType == .image {
                ChromeButton(symbol: "slider.horizontal.3", label: "Edit") { editing = EditTarget(asset: asset) }
                Spacer()
            }
            ChromeButton(symbol: "info.circle", label: "Details") { showsDetails = true }
            Spacer()
            ChromeButton(symbol: isHidden ? "eye" : "eye.slash", label: isHidden ? "Unhide" : "Hide") {
                library.toggleHidden([asset.localIdentifier])
            }
            // While comparing copies, the choice above the bar decides what goes.
            if choice == nil {
                Spacer()
                ChromeButton(symbol: "trash", label: "Delete") {
                    Task { _ = await actions.delete([asset], library: library) }
                }
            }
        }
        .padding(.horizontal, 16)
        // On a video, sit above the system player's own controls.
        .padding(.bottom, asset.mediaType == .video ? 96 : 8)
    }

    private func step(_ delta: Int, count: Int) {
        guard let position else { return }
        let next = position + delta
        if (0..<count).contains(next) {
            self.position = next
        }
    }

    /// Keeps the viewer on the same item across library changes.
    private func follow(_ assets: PHFetchResult<PHAsset>?) {
        guard let assets, assets.count > 0 else {
            dismiss()
            return
        }
        let found = currentAsset.map(assets.index(of:)) ?? NSNotFound
        let index = found == NSNotFound ? min(max(position ?? 0, 0), assets.count - 1) : found
        position = index
        shown = ShownItem(assets.object(at: index))
    }
}

/// A round control that stays legible over any photo.
struct ChromeButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChromeIcon(symbol: symbol)
        }
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }
}

struct ChromeIcon: View {
    let symbol: String
    /// Filled in, for a control that is switched on.
    var isOn = false

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(isOn ? .black : .white)
            .frame(width: 44, height: 44)
            .background(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
            // A larger symbol would spill out of its circle. Holding the button shows it large.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
