import GalleryCore
import Photos
import SwiftUI

/// The Library tab: every visible photo and video, newest first unless the owner chose another
/// order, grouped by month.
struct TimelineScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @State private var filter: MediaFilter = .all
    @State private var feed: MediaFeed
    @State private var showsSettings = false

    /// Takes the settings so the first fetch already uses them.
    init(settings: GallerySettings) {
        let query = LibraryQuery(settings: settings)
        _feed = State(initialValue: MediaFeed(groupsByChange: query.order == .recentlyChanged) {
            MediaFetch.library(query)
        })
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.isUnavailable {
                    MessageScreen(
                        symbol: "exclamationmark.triangle",
                        title: "The photo library isn't available",
                        message: "iOS reports that the library can't be read right now. Gallery shows it again as soon as it's available."
                    )
                } else {
                    MediaGrid(feed: feed, title: filter == .all ? "Library" : filter.title) {
                        if library.access == .limited {
                            LimitedAccessBanner()
                        }
                    } empty: {
                        empty
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { viewOptions }
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsScreen()
                .environment(library)
                .environment(cleaner)
        }
        .onChange(of: library.accessGeneration) { feed.reload() }
        .onChange(of: LibraryQuery(filter: filter, settings: library.settings.value)) { _, query in
            feed.update(groupsByChange: query.order == .recentlyChanged) { MediaFetch.library(query) }
        }
    }

    @ViewBuilder
    private var empty: some View {
        switch filter {
        case .all where !library.settings.value.hidesScreenshots:
            EmptyLibraryView(limited: library.access == .limited)
        case .all, .photos, .videos:
            MessageScreen(
                symbol: filter == .videos ? "play.rectangle" : "photo",
                title: filter == .all ? "No visible photos or videos" : filter == .videos ? "No visible videos" : "No visible photos",
                message: library.settings.value.hidesScreenshots && filter != .videos
                    ? "Gallery shows only what iOS lets it see, and screenshots are left out here. You can change that in Settings."
                    : "Gallery shows only what iOS lets it see. Choose All items to see everything visible."
            )
        }
    }

    private var viewOptions: some View {
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(MediaFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            Picker("Order", selection: library.settings.binding(\.order)) {
                ForEach(GallerySettings.Order.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
            .pickerStyle(.menu)
            Picker("Columns", selection: library.settings.binding(\.columns)) {
                ForEach(GallerySettings.columnRange, id: \.self) { count in
                    Text("\(count) columns").tag(count)
                }
            }
            .pickerStyle(.menu)
            Divider()
            Button("Settings…", systemImage: "gearshape") { showsSettings = true }
        } label: {
            Image(systemName: filter == .all
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("View options")
    }
}
