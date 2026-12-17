import GalleryCore
import Photos
import SwiftUI

/// A command one list adds to its grid's More menu, such as renaming a collection.
struct GridCommand: Identifiable {
    let title: String
    let symbol: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var id: String { title }
}

/// The grid used by every list of media: the timeline, albums, favorites and search results.
///
/// Tap opens the viewer. A long press, or Select, starts select mode, where taps toggle items, a
/// month's header takes the whole month, and a bottom bar works on the selection. Pinch changes the
/// number of columns.
struct MediaGrid<Banner: View, Empty: View>: View {
    let feed: MediaFeed
    let title: String
    let commands: [GridCommand]
    /// The collection shown here, so items can be taken out of it again.
    let collection: LocalCollection.ID?
    @ViewBuilder let banner: () -> Banner
    @ViewBuilder let empty: () -> Empty

    @Environment(PhotoLibraryModel.self) private var library
    @State private var viewer: ViewerStart?
    /// nil outside select mode. Holds identifiers, so it survives library changes.
    @State private var selection: Set<String>?
    @State private var actions = MediaActions()
    @State private var filing: FilingRequest?
    @State private var slideshow: SlideshowStart?
    @State private var pinchHandled = false

    init(
        feed: MediaFeed,
        title: String,
        commands: [GridCommand] = [],
        collection: LocalCollection.ID? = nil,
        @ViewBuilder banner: @escaping () -> Banner,
        @ViewBuilder empty: @escaping () -> Empty
    ) {
        self.feed = feed
        self.title = title
        self.commands = commands
        self.collection = collection
        self.banner = banner
        self.empty = empty
    }

    var body: some View {
        content
            .navigationTitle(selection.map { "\($0.count) selected" } ?? title)
            .toolbar { toolbarContent }
            .toolbar(selection == nil ? .automatic : .hidden, for: .tabBar)
            .undoToast(library.undo)
            .fullScreenCover(item: $viewer) { start in
                ViewerScreen(feed: feed, startIndex: start.index)
                    .environment(library)
            }
            .fullScreenCover(item: $slideshow) { start in
                SlideshowScreen(start: start)
                    .environment(library)
            }
            .sheet(item: $filing) { request in
                CollectionPicker(ids: request.ids) { selection = nil }
                    .environment(library)
            }
            .mediaActions(actions)
            .onAppear { feed.loadIfNeeded() }
            .onChange(of: library.hidden.list) { feed.reload() }
            .onChange(of: feed.assets) { trimSelection() }
    }

    @ViewBuilder
    private var content: some View {
        if !feed.isLoaded {
            ProgressView("Loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let assets = feed.assets, assets.count > 0 {
            grid(assets)
        } else {
            VStack(spacing: 0) {
                banner()
                empty()
            }
        }
    }

    private func grid(_ assets: PHFetchResult<PHAsset>) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: library.gridColumns)
        let showsMonths = feed.showsMonths && library.settings.value.showsMonthHeaders
        // Every section starts a new row. Without headers, that would leave a gap after each month.
        let sections = showsMonths ? feed.sections : [TimelineSection(month: nil, range: 0..<assets.count)]
        return ScrollView {
            banner()
            LazyVGrid(columns: columns, spacing: 2, pinnedViews: showsMonths ? [.sectionHeaders] : []) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.range, id: \.self) { index in
                            if index < assets.count {
                                tile(assets.object(at: index), index: index)
                            }
                        }
                    } header: {
                        if showsMonths {
                            SectionHeader(
                                title: Self.title(for: section.month),
                                isSelected: isSelected(section.range),
                                toggle: { toggleMonth(section.range) }
                            )
                        }
                    }
                }
            }
        }
        .simultaneousGesture(pinch)
    }

    private func tile(_ asset: PHAsset, index: Int) -> some View {
        let id = asset.localIdentifier
        return AssetTile(
            asset: asset,
            imageManager: library.imageManager,
            isFavorite: library.favorites.list.contains(id),
            isSelected: selection.map { $0.contains(id) },
            showsLength: library.settings.value.showsVideoLength,
            pixels: AssetTile.pixels(columns: library.gridColumns)
        )
        .contentShape(Rectangle())
        .onTapGesture { tap(id: id, index: index) }
        .onLongPressGesture(minimumDuration: 0.35) { startSelecting(with: id) }
        .accessibilityAddTraits(selection == nil ? .isButton : [.isButton, .isToggle])
        .accessibilityAction { tap(id: id, index: index) }
        .accessibilityAction(named: selection == nil ? "Select" : "Open") {
            if selection == nil {
                startSelecting(with: id)
            } else {
                viewer = ViewerStart(index: index)
            }
        }
    }

    // MARK: Selection

    private func tap(id: String, index: Int) {
        guard var current = selection else {
            viewer = ViewerStart(index: index)
            return
        }
        if current.contains(id) {
            current.remove(id)
        } else {
            current.insert(id)
        }
        selection = current
    }

    private func startSelecting(with id: String) {
        if selection == nil {
            selection = [id]
        }
    }

    /// Takes out what left the grid, such as an item that was hidden meanwhile or a kind that is
    /// filtered out now. Whatever happens to the selection happens only to items the grid shows.
    private func trimSelection() {
        guard feed.isLoaded, let selection else { return }
        let shown = selection.intersection(feed.ids)
        if shown.count < selection.count {
            self.selection = shown
        }
    }

    /// The selected items, in the order of the grid.
    private func selectedIDs() -> [String] {
        guard let selection else { return [] }
        return feed.ids.filter(selection.contains)
    }

    private func selectedAssets() -> [PHAsset] {
        guard let selection, let assets = feed.assets else { return [] }
        return assets.objects(at: IndexSet(feed.ids.indices.filter { selection.contains(feed.ids[$0]) }))
    }

    /// Whether a whole month is selected. nil outside select mode.
    private func isSelected(_ range: Range<Int>) -> Bool? {
        guard let selection else { return nil }
        guard selection.count >= range.count, range.upperBound <= feed.ids.count else { return false }
        return feed.ids[range].allSatisfy(selection.contains)
    }

    private func toggleMonth(_ range: Range<Int>) {
        guard let selection, range.upperBound <= feed.ids.count else { return }
        let month = feed.ids[range]
        self.selection = isSelected(range) == true ? selection.subtracting(month) : selection.union(month)
    }

    private var hasItems: Bool { (feed.assets?.count ?? 0) > 0 }

    private func play(_ assets: PHFetchResult<PHAsset>?) {
        if let assets, assets.count > 0 {
            slideshow = SlideshowStart(assets: assets, index: 0)
        }
    }

    private func playSelection() {
        let ids = selectedIDs()
        // Hidden items only in the Hidden album, the one grid that is open while they are unlocked.
        play(
            ids.count == feed.ids.count
                ? feed.assets
                : MediaFetch.identifiers(ids, includeHidden: library.isHiddenUnlocked)
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let selection {
            ToolbarItem(placement: .topBarLeading) {
                Button("Select All") { self.selection = Set(feed.ids) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { self.selection = nil }
                    .fontWeight(.semibold)
            }
            ToolbarItemGroup(placement: .bottomBar) {
                ShareMenu(assets: selectedAssets, actions: actions) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(selection.isEmpty)
                Spacer()
                Button {
                    library.toggleFavorites(selectedIDs())
                } label: {
                    Image(systemName: allSelectedAreFavorites ? "heart.slash" : "heart")
                }
                .accessibilityLabel(allSelectedAreFavorites ? "Remove from favorites" : "Add to favorites")
                .disabled(selection.isEmpty)
                Spacer()
                Button {
                    library.toggleHidden(selectedIDs())
                    self.selection = nil
                } label: {
                    Image(systemName: allSelectedAreHidden ? "eye" : "eye.slash")
                }
                .accessibilityLabel(allSelectedAreHidden ? "Unhide" : "Hide")
                .disabled(selection.isEmpty)
                Spacer()
                Button(role: .destructive) {
                    let assets = selectedAssets()
                    Task {
                        if await actions.delete(assets, library: library) {
                            self.selection = nil
                        }
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete")
                .disabled(selection.isEmpty)
                Spacer()
                selectionMenu(selection)
            }
        } else {
            if hasItems {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Select") { self.selection = [] }
                }
            }
            if hasItems || !commands.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { moreMenu }
            }
        }
    }

    private func selectionMenu(_ selection: Set<String>) -> some View {
        Menu {
            Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
                filing = FilingRequest(ids: selectedIDs())
            }
            .disabled(selection.isEmpty)
            if let collection {
                Button("Remove from Collection", systemImage: "rectangle.stack.badge.minus") {
                    library.remove(selectedIDs(), from: collection)
                    self.selection = nil
                }
                .disabled(selection.isEmpty)
            }
            Button("Slideshow", systemImage: "play.square.stack", action: playSelection)
                .disabled(selection.isEmpty)
            Button("Invert Selection", systemImage: "arrow.right.arrow.left") {
                self.selection = Set(feed.ids).subtracting(selection)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    private var moreMenu: some View {
        Menu {
            if hasItems {
                Button("Slideshow", systemImage: "play.square.stack") { play(feed.assets) }
            }
            ForEach(commands) { command in
                Button(command.title, systemImage: command.symbol, role: command.role, action: command.action)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    private var allSelectedAreHidden: Bool {
        guard let selection, !selection.isEmpty else { return false }
        return selection.allSatisfy(library.hidden.list.contains)
    }

    private var allSelectedAreFavorites: Bool {
        guard let selection, !selection.isEmpty else { return false }
        return selection.allSatisfy(library.favorites.list.contains)
    }

    // MARK: Pinch

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !pinchHandled else { return }
                if value.magnification > 1.25 {
                    library.gridColumns = max(2, library.gridColumns - 1)
                    pinchHandled = true
                } else if value.magnification < 0.8 {
                    library.gridColumns = min(7, library.gridColumns + 1)
                    pinchHandled = true
                }
            }
            .onEnded { _ in pinchHandled = false }
    }

    static func title(for month: MonthKey?) -> String {
        guard let start = month?.start(in: .current) else { return "Unknown date" }
        return start.formatted(.dateTime.month(.wide).year())
    }
}

extension MediaGrid where Banner == EmptyView {
    init(
        feed: MediaFeed,
        title: String,
        commands: [GridCommand] = [],
        collection: LocalCollection.ID? = nil,
        @ViewBuilder empty: @escaping () -> Empty
    ) {
        self.init(
            feed: feed, title: title, commands: commands, collection: collection, banner: { EmptyView() }, empty: empty
        )
    }
}

/// A month's name. In select mode it also selects or clears the whole month.
private struct SectionHeader: View {
    let title: String
    /// Whether every item of the month is selected. nil outside select mode.
    let isSelected: Bool?
    let toggle: () -> Void

    var body: some View {
        AdaptiveRow {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        } trailing: {
            if let isSelected {
                let action = isSelected ? "Deselect" : "Select"
                Button(action, action: toggle)
                    .font(.subheadline)
                    .accessibilityLabel("\(action) all in \(title)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
