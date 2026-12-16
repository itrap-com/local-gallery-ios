import GalleryCore
import SwiftUI

/// A view Gallery builds from dates, shapes or lengths, as a grid.
struct DerivedViewScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let view: DerivedView
    @State private var feed: MediaFeed

    init(view: DerivedView) {
        self.view = view
        _feed = State(initialValue: MediaFeed { MediaFetch.view(view) })
    }

    var body: some View {
        MediaGrid(feed: feed, title: view.title) {
            MessageScreen(
                symbol: view.symbol,
                title: view.emptyTitle,
                message: "Gallery looks only at what iOS lets it see. Items without a known date, size or length aren't listed."
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: library.accessGeneration) { feed.reload() }
        .onChange(of: scenePhase) { _, phase in
            // There may be new items, or a new day, since the list was made.
            if phase == .active {
                feed.reload()
            }
        }
    }
}

extension DerivedView {
    /// iOS already has an album called Portrait, for photos with depth, so shapes get other names
    /// than on Android.
    var title: String {
        switch self {
        case .onThisDay: "On This Day"
        case .thisWeek: "This Week"
        case .thisMonth: "This Month"
        case .thisYear: "This Year"
        case .last30Days: "Last 30 Days"
        case .portraits: "Vertical"
        case .landscapes: "Horizontal"
        case .squares: "Square"
        case .shortClips: "Short Clips"
        case .longVideos: "Long Videos"
        }
    }

    var symbol: String {
        switch self {
        case .onThisDay: "calendar.badge.clock"
        case .thisWeek, .thisMonth, .thisYear: "calendar"
        case .last30Days: "clock.arrow.circlepath"
        case .portraits: "rectangle.portrait"
        case .landscapes: "rectangle"
        case .squares: "square"
        case .shortClips: "timer"
        case .longVideos: "film"
        }
    }

    fileprivate var emptyTitle: String {
        switch self {
        case .onThisDay: "Nothing from this day in earlier years"
        case .thisWeek: "Nothing from this week"
        case .thisMonth: "Nothing from this month"
        case .thisYear: "Nothing from this year"
        case .last30Days: "Nothing from the last 30 days"
        case .portraits: "No visible vertical photos or videos"
        case .landscapes: "No visible horizontal photos or videos"
        case .squares: "No visible square photos or videos"
        case .shortClips: "No visible videos under 30 seconds"
        case .longVideos: "No visible videos of 5 minutes or more"
        }
    }
}
