import Foundation

struct LibraryItem: Identifiable {
    let folder: URL
    let meta: NotebookMeta
    var id: UUID { meta.id }
}

/// 本機資料夾讀寫。所有寫入皆為 atomic。
final class NotebookStore {
    let root: URL
    private let fm = FileManager.default

    private static let metaEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let pageEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(root: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? docs.appendingPathComponent("Notebooks", isDirectory: true)
        try? fm.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func listNotebooks() -> [LibraryItem] {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var items: [LibraryItem] = []
        for d in dirs {
            if let meta = try? loadMeta(folder: d) { items.append(LibraryItem(folder: d, meta: meta)) }
        }
        return items.sorted { $0.meta.modifiedAt > $1.meta.modifiedAt }
    }

    @discardableResult
    func createNotebook(title: String) throws -> URL {
        let id = UUID()
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "_")
        let folder = root.appendingPathComponent("\(safe)-\(id.uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        let meta = NotebookMeta(id: id, title: title, createdAt: now, modifiedAt: now,
                                pageFiles: ["page_01.json"], pdfFile: nil)
        try saveMeta(meta, folder: folder)
        try savePage(.blank(), file: "page_01.json", folder: folder)
        return folder
    }

    func deleteNotebook(folder: URL) throws { try fm.removeItem(at: folder) }

    func loadMeta(folder: URL) throws -> NotebookMeta {
        let data = try Data(contentsOf: folder.appendingPathComponent("meta.json"))
        return try Self.decoder.decode(NotebookMeta.self, from: data)
    }

    func saveMeta(_ meta: NotebookMeta, folder: URL) throws {
        var m = meta
        m.modifiedAt = Date()
        try Self.metaEncoder.encode(m).write(to: folder.appendingPathComponent("meta.json"), options: .atomic)
    }

    func loadPage(file: String, folder: URL) throws -> PageModel {
        let data = try Data(contentsOf: folder.appendingPathComponent(file))
        return try Self.decoder.decode(PageModel.self, from: data)
    }

    func savePage(_ page: PageModel, file: String, folder: URL) throws {
        try Self.pageEncoder.encode(page).write(to: folder.appendingPathComponent(file), options: .atomic)
    }
}
