import Foundation

struct RemoteItem: Equatable {
    var path: String          // 相對於 adapter 根目錄，以 "/" 分隔、無開頭斜線、NFC 正規化
    var isDirectory: Bool
    var size: Int64
    var etag: String?
    var modified: Date?

    /// 用來判斷「遠端有沒有變」的簽章：優先 ETag，否則 大小+修改時間
    var signature: String {
        etag ?? "\(size)-\(modified?.timeIntervalSince1970 ?? 0)"
    }
}

enum StorageError: Error, LocalizedError {
    case http(Int, String)
    case badResponse
    var errorDescription: String? {
        switch self {
        case .http(let code, let what): return "HTTP \(code)（\(what)）"
        case .badResponse: return "伺服器回應格式不正確"
        }
    }
}

/// 雲端儲存適配器。WebDAV 已實作；Google Drive / Dropbox / Box 之後各寫一個符合此協議的類別即可，
/// SyncEngine 完全不用改。
protocol StorageAdapter: AnyObject {
    func ensureDirectory(_ path: String) async throws
    /// 遞迴列出 dir 底下所有檔案與資料夾（路徑相對於 adapter 根目錄）
    func listRecursive(_ dir: String) async throws -> [RemoteItem]
    func stat(_ path: String) async throws -> RemoteItem?
    func upload(local: URL, to remotePath: String) async throws
    func download(remotePath: String, to local: URL) async throws
    func delete(_ remotePath: String) async throws
}
