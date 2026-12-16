import SwiftUI

@main
struct GalleryApp: App {
    @State private var library: PhotoLibraryModel
    @State private var cleaner: DuplicateCleaner
    private let shield: PrivacyShield

    init() {
        ShareExporter.removeLeftovers()
        let model = PhotoLibraryModel()
        _library = State(initialValue: model)
        _cleaner = State(initialValue: DuplicateCleaner(library: model))
        shield = PrivacyShield { model.isHiddenUnlocked }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(cleaner)
        }
    }
}
