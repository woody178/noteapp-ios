import SwiftUI

@MainActor
final class LibraryModel: ObservableObject {
    @Published var items: [LibraryItem] = []
    private let store = NotebookStore()

    func reload() { items = store.listNotebooks() }

    func create() {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        _ = try? store.createNotebook(title: "筆記 \(f.string(from: Date()))")
        reload()
    }

    func delete(at offsets: IndexSet) {
        for i in offsets { try? store.deleteNotebook(folder: items[i].folder) }
        reload()
    }
}

struct LibraryView: View {
    @StateObject private var lib = LibraryModel()
    @State private var showSync = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(lib.items) { item in
                    NavigationLink(value: item.folder) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.meta.title).font(.headline)
                            Text("\(item.meta.pageFiles.count) 頁 · \(item.meta.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete(perform: lib.delete)
            }
            .overlay { if lib.items.isEmpty { Text("按右上角 + 建立第一本筆記").foregroundColor(.secondary) } }
            .navigationTitle("我的筆記")
            .navigationDestination(for: URL.self) { EditorView(folder: $0) }
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSync = true } label: { Image(systemName: "arrow.triangle.2.circlepath.icloud") }
                    Button { lib.create() } label: { Image(systemName: "plus") }
                }
            }
            .onAppear { lib.reload() }
            .sheet(isPresented: $showSync, onDismiss: { lib.reload() }) { SyncSettingsView() }
        }
    }
}
