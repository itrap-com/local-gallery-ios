import GalleryCore
import SwiftUI

/// One of Gallery's collections as a grid. Its menu renames, pins and deletes it.
struct CollectionScreen: View {
    let id: LocalCollection.ID
    /// The name when the screen opened, for the moment after the collection is deleted.
    let openingName: String
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var feed = MediaFeed { MediaFetch.identifiers([]) }
    @State private var isRenaming = false
    @State private var name = ""
    @State private var confirmsDelete = false

    var body: some View {
        MediaGrid(feed: feed, title: collection?.name ?? openingName, commands: commands, collection: id) {
            MessageScreen(
                symbol: "square.stack.3d.up",
                title: "Nothing visible here",
                message: "Select photos or videos anywhere in Gallery and choose Add to Collection."
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: collection?.items) { load() }
        .onChange(of: library.accessGeneration) { feed.reload() }
        .namePrompt("Rename Collection", action: "Rename", isPresented: $isRenaming, name: $name) {
            library.collections.update { $0.rename(id, to: name) }
        }
        .confirmationDialog("Delete Collection?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Collection", role: .destructive) {
                dismiss()
                library.collections.update { $0.delete(id) }
                library.pins.update { _ = $0.remove([id]) }
            }
        } message: {
            Text("Only the collection goes away. Its photos and videos stay in your library.")
        }
    }

    private var collection: LocalCollection? { library.collections.value[id] }

    private var commands: [GridCommand] {
        [
            GridCommand(title: "Rename Collection…", symbol: "pencil") {
                name = collection?.name ?? ""
                isRenaming = true
            },
            library.pinCommand(for: id),
            GridCommand(title: "Delete Collection…", symbol: "trash", role: .destructive) { confirmsDelete = true },
        ]
    }

    private func load() {
        guard let ids = collection?.items.ids else { return }
        feed.update { MediaFetch.identifiers(ids) }
    }
}
