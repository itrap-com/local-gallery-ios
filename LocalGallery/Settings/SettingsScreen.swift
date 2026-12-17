import GalleryCore
import SwiftUI

/// Gallery's few preferences. They are stored on this iPhone, next to its favorites and collections.
struct SettingsScreen: View {
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(DuplicateCleaner.self) private var cleaner
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsReset = false
    @State private var clearedScanData = false

    var body: some View {
        let settings = library.settings
        NavigationStack {
            Form {
                Section {
                    Picker("Order", selection: settings.binding(\.order)) {
                        ForEach(GallerySettings.Order.allCases, id: \.self) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    Toggle("Hide Screenshots", isOn: settings.binding(\.hidesScreenshots))
                } header: {
                    Text("Library")
                } footer: {
                    Text("Screenshots stay in Albums and Search. Nothing is deleted.")
                }
                Section("Grids") {
                    Picker("Columns", selection: settings.binding(\.columns)) {
                        ForEach(GallerySettings.columnRange, id: \.self) { count in
                            Text("\(count)").tag(count)
                        }
                    }
                    Toggle("Show Months", isOn: settings.binding(\.showsMonthHeaders))
                    Toggle("Show Video Length", isOn: settings.binding(\.showsVideoLength))
                }
                Section("When Gallery Opens") {
                    Toggle("Reopen Last Tab", isOn: settings.binding(\.reopensLastTab))
                    Picker("Start On", selection: settings.binding(\.startTab)) {
                        ForEach(GallerySettings.StartTab.allCases, id: \.self) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .disabled(settings.value.reopensLastTab)
                }
                Section("Slideshow") {
                    Picker("Time per Photo", selection: settings.binding(\.slideshowSeconds)) {
                        ForEach(GallerySettings.slideshowChoices, id: \.self) { seconds in
                            Text("\(seconds) seconds").tag(seconds)
                        }
                    }
                }
                Section {
                    Button(clearedScanData ? "Scan Data Cleared" : "Clear Scan Data") {
                        cleaner.clearScanData()
                        clearedScanData = true
                    }
                    .disabled(clearedScanData || cleaner.isScanning)
                } header: {
                    Text("Clean Duplicates")
                } footer: {
                    Text("For each item it checked, Gallery remembers a fingerprint, the size and when it last changed, so the next scan is quicker. Names, albums and places aren't stored, and backups leave this data out.")
                }
                Section {
                    Button("Reset Settings", role: .destructive) { confirmsReset = true }
                } footer: {
                    Text("Gallery keeps settings, favorites and collections on this iPhone, and they are part of its iCloud and computer backups. On a new iPhone, lists may not find their photos again, and hidden items may show. Gallery itself works offline and never uploads anything.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Reset Settings?", isPresented: $confirmsReset, titleVisibility: .visible) {
                Button("Reset Settings", role: .destructive) {
                    settings.update { $0 = GallerySettings() }
                }
            } message: {
                Text("Your favorites, hidden items and collections stay as they are.")
            }
        }
    }
}

extension GallerySettings.Order {
    var title: String {
        switch self {
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        case .recentlyChanged: "Recently changed"
        }
    }
}

extension GallerySettings.StartTab {
    var title: String {
        switch self {
        case .library: "Library"
        case .albums: "Albums"
        case .search: "Search"
        }
    }
}
