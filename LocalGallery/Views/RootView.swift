import GalleryCore
import SwiftUI
import UIKit

/// Chooses the screen for the current photo access state. Every state has a designed screen.
struct RootView: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @Environment(\.scenePhase) private var scenePhase

    private func refresh() {
        library.loadStores()
        library.refreshAccess()
    }

    var body: some View {
        Group {
            switch library.access {
            case .notDetermined:
                AccessRationaleView()
            case .denied, .restricted:
                AccessDeniedView(restricted: library.access == .restricted)
            case .limited, .full:
                if library.hidden.state == .ready {
                    MainTabs(openingTab: library.settings.value.openingTab)
                } else {
                    HiddenListProblemView()
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification
        )) { _ in
            library.loadStores()
        }
        // Copies found under the old access may not be visible any more.
        .onChange(of: library.accessGeneration) { cleaner.stop() }
        // Watched here and not on the review's own screen, which would first show the item once more.
        .onChange(of: library.hidden.list) { cleaner.refresh() }
    }
}

/// Shown instead of the library while Gallery can't tell which items are hidden.
private struct HiddenListProblemView: View {
    @Environment(PhotoLibraryModel.self) private var library

    var body: some View {
        switch library.hidden.state {
        case .ready, .unreadable:
            MessageScreen(
                symbol: "lock.iphone",
                title: "Gallery can't read its lists yet",
                message: "iOS keeps your favorites and hidden list closed while this iPhone is locked. Gallery waits for them, so a hidden item never shows by mistake.",
                actionTitle: "Try Again",
                action: library.loadStores
            )
        case .newer:
            MessageScreen(
                symbol: "arrow.down.app",
                title: "Update Gallery",
                message: "A newer version of Gallery saved your hidden list, and this version can't read it. Your library stays closed here, so a hidden item never shows by mistake."
            )
        case .damaged:
            MessageScreen(
                symbol: "exclamationmark.triangle",
                title: "Your hidden list is damaged",
                message: "Gallery can't read which items you had hidden. If you continue, they show in your library again until you hide them once more.",
                actionTitle: "Continue",
                action: library.hidden.startOver
            )
        }
    }
}

/// The three tabs, as in the Android app's bottom navigation.
struct MainTabs: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: GallerySettings.StartTab

    init(openingTab: GallerySettings.StartTab) {
        _tab = State(initialValue: openingTab)
    }

    var body: some View {
        TabView(selection: $tab) {
            TimelineScreen(settings: library.settings.value)
                .tabItem { Label(GallerySettings.StartTab.library.title, systemImage: "photo.on.rectangle") }
                .tag(GallerySettings.StartTab.library)
            AlbumsScreen()
                .tabItem { Label(GallerySettings.StartTab.albums.title, systemImage: "rectangle.stack") }
                .tag(GallerySettings.StartTab.albums)
            SearchScreen()
                .tabItem { Label(GallerySettings.StartTab.search.title, systemImage: "magnifyingglass") }
                .tag(GallerySettings.StartTab.search)
        }
        // Hidden locks when the owner switches tabs or Gallery goes to the background. A brief
        // inactive moment (a system alert, the app switcher) only raises the privacy shield.
        .onChange(of: tab) { _, tab in
            library.isHiddenUnlocked = false
            library.settings.update { $0.lastTab = tab }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                library.isHiddenUnlocked = false
            }
        }
    }
}
