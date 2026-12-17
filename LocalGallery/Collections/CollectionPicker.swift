import GalleryCore
import SwiftUI

/// Items waiting for the owner to pick a collection.
struct FilingRequest: Identifiable {
    let id = UUID()
    let ids: [String]
}

/// Puts items into one of Gallery's collections, or into a new one.
struct CollectionPicker: View {
    let ids: [String]
    var onAdd: () -> Void = {}
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("New Collection…", systemImage: "plus") {
                        name = ""
                        isNaming = true
                    }
                } footer: {
                    Text("A collection is a list inside Gallery. Your photos stay where they are, and Photos doesn't see it.")
                }
                if !collections.isEmpty {
                    Section("Collections") {
                        ForEach(collections) { collection in
                            row(collection)
                        }
                    }
                }
            }
            .navigationTitle("Add to Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .namePrompt("New Collection", action: "Create", isPresented: $isNaming, name: $name) {
                if let id = library.collections.update({ $0.create(named: name) }) {
                    add(to: id)
                }
            }
        }
        .presentationDetents([.medium, .large])
        // At half height iOS lets the photos shine through, and the text gets hard to read.
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private var collections: [LocalCollection] { library.collections.value.collections }

    private func row(_ collection: LocalCollection) -> some View {
        let holdsAll = ids.allSatisfy(Set(collection.items.ids).contains)
        return Button {
            add(to: collection.id)
        } label: {
            HStack {
                Text(collection.name)
                    .foregroundStyle(Color.primary)
                Spacer()
                if holdsAll {
                    Image(systemName: "checkmark")
                        .accessibilityLabel("Already added")
                }
            }
        }
    }

    private func add(to collection: LocalCollection.ID) {
        library.add(ids, to: collection)
        dismiss()
        onAdd()
    }
}

extension View {
    /// Asks for a name. A blank one changes nothing.
    func namePrompt(
        _ title: String,
        action: String,
        isPresented: Binding<Bool>,
        name: Binding<String>,
        perform: @escaping () -> Void
    ) -> some View {
        alert(title, isPresented: isPresented) {
            TextField("Name", text: name)
            Button("Cancel", role: .cancel) {}
            Button(action, action: perform)
        }
    }
}
