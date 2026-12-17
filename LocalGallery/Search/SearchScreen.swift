import GalleryCore
import Photos
import SwiftUI

/// The Search tab. Everything runs on this iPhone: the text is parsed locally, never logged and
/// never sent anywhere.
///
/// It understands kinds ("videos", "selfies", "gifs", "favorites"), dates ("2024", "oct 2023", "this
/// week"), shapes and lengths ("square", "short clips"), and the names of albums and collections.
struct SearchScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var feed = Self.newFeed()
    @State private var query = SearchQuery()

    private static let suggestions: [(String, String)] = [
        ("Today", "calendar"), ("This week", "calendar"), ("This month", "calendar"),
        ("Favorites", "heart"), ("Videos", "play.rectangle"), ("Selfies", "person.crop.square"),
        ("Screenshots", "camera.viewfinder"), ("Live Photos", "livephoto"), ("Panoramas", "pano"),
        ("GIFs", "square.stack"), ("Slo-mo", "slowmo"), ("Short clips", "timer"),
    ]

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    suggestionList
                } else {
                    MediaGrid(feed: feed, title: "Search") {
                        MessageScreen(
                            symbol: "magnifyingglass",
                            title: "No matches",
                            message: "Nothing visible matches. Search understands kinds such as videos or selfies, dates such as 2024 or this week, shapes such as square, and the names of your albums and collections."
                        )
                    }
                }
            }
            .navigationTitle("Search")
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Videos, 2024, an album…")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
        .task(id: text) {
            // A short pause, so the library isn't fetched on every keystroke.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            run(SearchQuery.parse(text))
        }
        .onChange(of: library.favorites.list) {
            if query.kinds.contains(.favorite) {
                run(query)
            }
        }
        .onChange(of: library.collections.value) {
            if !query.terms.isEmpty || query.phrase != nil {
                run(query)
            }
        }
        .onChange(of: library.accessGeneration) { run(query) }
        .onChange(of: scenePhase) { _, phase in
            // There may be new items, or a new day, since the search ran.
            if phase == .active {
                run(query)
            }
        }
    }

    private var suggestionList: some View {
        List {
            Section("Try") {
                ForEach(Self.suggestions, id: \.0) { title, symbol in
                    Button {
                        text = title.lowercased()
                    } label: {
                        Label(title, systemImage: symbol)
                    }
                }
            }
            Section {
                Text("Search runs only on this iPhone. Gallery doesn't keep or send what you type.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func newFeed() -> MediaFeed {
        MediaFeed { MediaFetch.identifiers([]) }
    }

    private func run(_ next: SearchQuery) {
        if next != query {
            query = next
            // Until its own results are there, a search must not show the last one's.
            feed = Self.newFeed()
        }
        guard !next.isEmpty else { return }
        let search = LibrarySearch(
            query: next,
            favorites: library.favorites.list.ids,
            collections: library.collections.value.collections,
            calendar: .current
        )
        feed.update { search.fetch() }
    }
}

/// Runs one parsed search against the photo library, off the main thread.
///
/// Screenshots, Live Photos, GIFs and the other kinds come from the system's own smart albums, so no
/// item is classified by Gallery itself.
private struct LibrarySearch: Sendable {
    let query: SearchQuery
    let favorites: [String]
    let collections: [LocalCollection]
    let calendar: Calendar

    private static let smartAlbums: [(SearchKind, PHAssetCollectionSubtype)] = [
        (.screenshot, .smartAlbumScreenshots), (.live, .smartAlbumLivePhotos),
        (.panorama, .smartAlbumPanoramas), (.selfie, .smartAlbumSelfPortraits),
        (.animated, .smartAlbumAnimated), (.raw, .smartAlbumRAW), (.burst, .smartAlbumBursts),
        (.slowMotion, .smartAlbumSlomoVideos), (.timeLapse, .smartAlbumTimelapses),
    ]

    func fetch() -> PHFetchResult<PHAsset> {
        var wanted = predicate
        if query.needsItemCheck {
            // PhotoKit can't look for a shape, a length or a month in any year, so each item that
            // passes the rest is checked here.
            wanted = Self.oneOf(MediaFetch.matches(in: PHAsset.fetchAssets(with: MediaFetch.options(wanted))) {
                query.accepts($0, in: calendar)
            })
        }
        if let phrase = query.phrase {
            // "Times Square" is an album as well as a shape.
            let named = items(inListsNamed: [phrase])
            if let filter = wanted, !named.isEmpty {
                wanted = NSCompoundPredicate(orPredicateWithSubpredicates: [filter, Self.oneOf(named)])
            }
        }
        return PHAsset.fetchAssets(with: MediaFetch.options(wanted))
    }

    /// The part of the search PhotoKit answers itself, or nil when there is none.
    private var predicate: NSPredicate? {
        var parts: [NSPredicate] = []
        var kinds: [NSPredicate] = []
        if query.kinds.contains(.photo) {
            kinds.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        }
        if query.kinds.contains(.video) {
            kinds.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        }
        let smart = Self.smartAlbums.filter { query.kinds.contains($0.0) }
        if !smart.isEmpty {
            kinds.append(Self.oneOf(smart.flatMap { Self.items(inSmartAlbum: $0.1) }))
        }
        if !kinds.isEmpty {
            parts.append(NSCompoundPredicate(orPredicateWithSubpredicates: kinds))
        }
        if query.kinds.contains(.favorite) {
            parts.append(Self.oneOf(favorites))
        }
        if !query.terms.isEmpty {
            parts.append(Self.oneOf(items(inListsNamed: query.terms)))
        }
        if let interval = query.date?.interval(in: calendar) {
            parts.append(MediaFetch.taken(in: interval))
        }
        return parts.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    private static func oneOf(_ ids: [String]) -> NSPredicate {
        NSPredicate(format: "localIdentifier IN %@", ids)
    }

    private static func items(inSmartAlbum subtype: PHAssetCollectionSubtype) -> [String] {
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            .firstObject
            .map { identifiers(of: MediaFetch.collection($0)) } ?? []
    }

    /// Everything in the albums and collections whose names contain all the terms.
    private func items(inListsNamed terms: [String]) -> [String] {
        var ids = collections.filter { SearchQuery.name($0.name, contains: terms) }.flatMap(\.items.ids)
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        albums.enumerateObjects { album, _, _ in
            guard album.assetCollectionSubtype != .albumCloudShared,
                  let title = album.localizedTitle, SearchQuery.name(title, contains: terms)
            else { return }
            ids += Self.identifiers(of: MediaFetch.collection(album))
        }
        return ids
    }

    private static func identifiers(of result: PHFetchResult<PHAsset>) -> [String] {
        var ids: [String] = []
        ids.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }
}
