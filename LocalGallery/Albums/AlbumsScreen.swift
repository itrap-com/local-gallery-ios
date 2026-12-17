import GalleryCore
import Photos
import SwiftUI

/// The Albums tab: Favorites and the albums iOS fills by itself, Gallery's collections, the owner's
/// albums, views by date, shape and length, and the utilities.
struct AlbumsScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var model = AlbumsModel()
    @State private var isNaming = false
    @State private var name = ""
    @State private var showsSettings = false

    /// The largest text sizes need the whole width for a name.
    private var columns: [GridItem] {
        textSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.isLoaded {
                    ScrollView {
                        if library.access == .limited {
                            LimitedAccessBanner()
                        }
                        VStack(alignment: .leading, spacing: 24) {
                            cards(model.system)
                            collections
                            if !model.user.isEmpty {
                                section("My Albums") { cards(pinnedFirst(model.user), canPin: true) }
                            }
                            browse
                            utilities
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    // Back at the album list means Hidden was left: lock it.
                    .onAppear { library.isHiddenUnlocked = false }
                } else {
                    ProgressView("Loading albums")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Albums")
            .navigationDestination(for: AlbumRoute.self) { route in
                if case .collection(let id) = route.source {
                    CollectionScreen(id: id, openingName: route.title)
                } else {
                    AlbumScreen(route: route)
                }
            }
            .navigationDestination(for: DerivedView.self) { view in
                DerivedViewScreen(view: view)
            }
            .navigationDestination(for: HiddenRoute.self) { _ in
                HiddenScreen()
            }
            .navigationDestination(for: CleanDuplicatesRoute.self) { _ in
                CleanDuplicatesScreen()
            }
            .namePrompt("New Collection", action: "Create", isPresented: $isNaming, name: $name) {
                library.collections.update { _ = $0.create(named: name) }
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsScreen()
                .environment(library)
                .environment(cleaner)
        }
        .onAppear {
            model.reload(
                favorites: library.favorites.list.ids, collections: library.collections.value.collections
            )
        }
        .onChange(of: library.favorites.list) { _, list in model.reload(favorites: list.ids) }
        .onChange(of: library.collections.value) { _, shelf in model.reload(collections: shelf.collections) }
        .onChange(of: library.accessGeneration) { model.reload() }
        .onChange(of: library.hidden.list) { model.reload() }
    }

    // MARK: Sections

    private var collections: some View {
        section("Collections") {
            if model.collections.isEmpty {
                Text("Group photos without moving them. Select some anywhere in Gallery and choose Add to Collection.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                cards(pinnedFirst(model.collections), canPin: true)
            }
        } trailing: {
            Button("New", systemImage: "plus") {
                name = ""
                isNaming = true
            }
            .accessibilityLabel("New collection")
        }
    }

    private var browse: some View {
        section("Browse") {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(DerivedView.allCases, id: \.self) { view in
                    NavigationLink(value: view) {
                        Label(view.title, systemImage: view.symbol)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .padding(12)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var utilities: some View {
        section("Utilities") {
            NavigationLink(value: CleanDuplicatesRoute()) {
                UtilityRow(
                    symbol: "square.on.square",
                    title: "Clean Duplicates",
                    caption: "Find photos saved twice and similar ones"
                )
            }
            // No cover and no count: the row reveals nothing until it is unlocked.
            NavigationLink(value: HiddenRoute()) {
                UtilityRow(
                    symbol: "eye.slash",
                    title: "Hidden",
                    caption: "Hidden from Gallery views · Face ID or passcode",
                    isLocked: true
                )
            }
            Button { showsSettings = true } label: {
                UtilityRow(symbol: "gearshape", title: "Settings", caption: "Order, grids, opening and slideshow")
            }
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View, Trailing: View>(
        _ title: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveRow {
                Text(title)
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                trailing()
            }
            content()
        }
    }

    private func cards(_ albums: [AlbumSummary], canPin: Bool = false) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(albums) { album in
                NavigationLink(value: AlbumRoute(album)) {
                    AlbumCard(
                        album: album, imageManager: library.imageManager, isPinned: library.pins.list.contains(album.id)
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if canPin {
                        let command = library.pinCommand(for: album.id)
                        Button(command.title, systemImage: command.symbol, action: command.action)
                    }
                }
            }
        }
    }

    private func pinnedFirst(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        let pins = library.pins.list
        return albums.filter { pins.contains($0.id) } + albums.filter { !pins.contains($0.id) }
    }
}

extension PhotoLibraryModel {
    /// Moves an album or collection to the front of its section, or back to its usual place.
    func pinCommand(for id: String) -> GridCommand {
        let isPinned = pins.list.contains(id)
        return GridCommand(title: isPinned ? "Unpin" : "Pin to Top", symbol: isPinned ? "pin.slash" : "pin") { [pins] in
            pins.update { _ = $0.toggle([id]) }
        }
    }
}

private struct UtilityRow: View {
    let symbol: String
    let title: String
    let caption: String
    var isLocked = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 28)
                // The symbols keep their columns, and the text gets the room.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: isLocked ? "lock.fill" : "chevron.right")
                .foregroundStyle(.secondary)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

/// A navigation value for one album. Hashable by identity, so it is cheap to push.
struct AlbumRoute: Hashable {
    let id: String
    let title: String
    let source: AlbumSummary.Source

    init(_ album: AlbumSummary) {
        id = album.id
        title = album.title
        source = album.source
    }

    static func == (lhs: AlbumRoute, rhs: AlbumRoute) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct AlbumCard: View {
    let album: AlbumSummary
    let imageManager: PHCachingImageManager
    let isPinned: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                // Below its cover a long name would be cut off, so it goes next to a smaller one.
                HStack(spacing: 16) {
                    cover
                        .frame(width: 110)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(3)
                        count
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    cover
                    Label(album.title, systemImage: album.symbol)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    count
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.count) \(album.count == 1 ? "item" : "items")\(isPinned ? ", pinned" : "")")
        .accessibilityAddTraits(.isButton)
    }

    private var count: some View {
        Text(album.count.formatted())
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var cover: some View {
        Group {
            if let cover = album.cover {
                AssetTile(asset: cover, imageManager: imageManager, pixels: AssetTile.pixels(columns: 2))
            } else {
                RoundedRectangle(cornerRadius: 0)
                    .fill(Color.secondary.opacity(0.12))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: album.symbol)
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.5), in: Circle())
                    .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

/// One album from Photos, or Favorites, as a grid.
struct AlbumScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    let route: AlbumRoute
    @State private var feed: MediaFeed

    init(route: AlbumRoute) {
        self.route = route
        _feed = State(initialValue: MediaFeed(showsMonths: true, fetch: Self.fetch(for: route.source, favorites: [])))
    }

    var body: some View {
        MediaGrid(feed: feed, title: route.title, commands: commands) {
            MessageScreen(
                symbol: "rectangle.stack",
                title: isFavorites ? "No favorites yet" : "Nothing visible here",
                message: isFavorites
                    ? "Tap the heart on any photo or video to add it. Favorites are stored by Gallery on this iPhone and included in its iCloud and computer backups."
                    : "This album has no photos or videos Gallery can see."
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if isFavorites {
                feed.update(Self.fetch(for: route.source, favorites: library.favorites.list.ids))
            }
        }
        .onChange(of: library.favorites.list) { _, list in
            if isFavorites {
                feed.update(Self.fetch(for: route.source, favorites: list.ids))
            }
        }
        .onChange(of: library.accessGeneration) { feed.reload() }
    }

    private var isFavorites: Bool {
        if case .favorites = route.source { return true }
        return false
    }

    /// Only the owner's own albums can be pinned; the others have a fixed place.
    private var commands: [GridCommand] {
        guard case .album(let album) = route.source, album.assetCollectionType == .album else { return [] }
        return [library.pinCommand(for: route.id)]
    }

    private static func fetch(for source: AlbumSummary.Source, favorites: [String]) -> MediaFeed.Fetch {
        switch source {
        case .favorites, .collection:
            return { MediaFetch.identifiers(favorites) }
        case .album(let album):
            return { MediaFetch.collection(album) }
        }
    }
}

/// Navigation value for the Hidden album.
struct HiddenRoute: Hashable {}
