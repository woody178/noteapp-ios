import Foundation
import CryptoKit

struct LocalFile: Equatable {
    let path: String      // 相對於 localRoot，NFC
    let size: Int64
    let mtime: Double
    let hash: String      // SHA-256
}

struct SyncStateEntry: Codable, Equatable {
    var localHash: String
    var localSize: Int64
    var localMTime: Double
    var remoteSignature: String
}

struct SyncState: Codable {
    var entries: [String: SyncStateEntry] = [:]
}

enum SyncAction: Equatable {
    case none, upload, download, deleteRemote, deleteLocal, conflict, adopt, dropState
}

struct SyncReport {
    var uploaded: [String] = []
    var downloaded: [String] = []
    var deletedRemote: [String] = []
    var deletedLocal: [String] = []
    var conflicts: [String] = []
    var errors: [String] = []

    var summary: String {
        "上傳 \(uploaded.count)、下載 \(downloaded.count)、遠端刪除 \(deletedRemote.count)、"
        + "本機刪除 \(deletedLocal.count)、衝突 \(conflicts.count)、錯誤 \(errors.count)"
    }
}

/// 三方比對（本機 / 遠端 / 上次同步狀態）的純函式，方便單元測試。
enum SyncPlanner {
    static func decide(local: LocalFile?, remote: RemoteItem?, state: SyncStateEntry?) -> SyncAction {
        switch (local != nil, remote != nil) {
        case (false, false):
            return state == nil ? .none : .dropState
        default: break
        }

        guard let s = state else {
            // 首次遇到
            if let l = local, let r = remote { return l.size == r.size ? .adopt : .conflict }
            return local != nil ? .upload : .download
        }

        if let l = local, let r = remote {
            let localChanged = l.hash != s.localHash
            let remoteChanged = r.signature != s.remoteSignature
            if localChanged && remoteChanged { return .conflict }
            if localChanged { return .upload }
            if remoteChanged { return .download }
            return .none
        }
        if let l = local {                       // 遠端被刪
            return l.hash != s.localHash ? .upload : .deleteLocal
        }
        if let r = remote {                      // 本機被刪
            return r.signature != s.remoteSignature ? .download : .deleteRemote
        }
        return .none
    }
}

/// 增量同步引擎：只傳有變的檔案；刪除會雙向傳播；兩邊都改則保留兩份（本機舊版改名為 *.conflict-時間.*）。
final class SyncEngine {
    private let adapter: StorageAdapter
    private let localRoot: URL
    private let remoteRoot: String
    private let fm = FileManager.default
    private var stateURL: URL { localRoot.appendingPathComponent(".sync_state.json") }

    init(adapter: StorageAdapter, localRoot: URL, remoteRoot: String) {
        self.adapter = adapter
        self.localRoot = localRoot.resolvingSymlinksInPath()
        self.remoteRoot = remoteRoot.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func sync() async throws -> SyncReport {
        var report = SyncReport()
        var state = loadState()

        try await adapter.ensureDirectory(remoteRoot)
        let local = try scanLocal(previous: state)
        let remoteItems = try await adapter.listRecursive(remoteRoot)

        var remote: [String: RemoteItem] = [:]
        for it in remoteItems where !it.isDirectory {
            var rel = it.path
            if !remoteRoot.isEmpty, rel.hasPrefix(remoteRoot + "/") { rel.removeFirst(remoteRoot.count + 1) }
            remote[rel] = it
        }

        let paths = Set(local.keys).union(remote.keys).union(state.entries.keys).sorted()
        for p in paths {
            let action = SyncPlanner.decide(local: local[p], remote: remote[p], state: state.entries[p])
            do {
                switch action {
                case .none: break
                case .dropState: state.entries[p] = nil
                case .adopt:
                    let l = local[p]!, r = remote[p]!
                    state.entries[p] = SyncStateEntry(localHash: l.hash, localSize: l.size,
                                                      localMTime: l.mtime, remoteSignature: r.signature)
                case .upload:
                    state.entries[p] = try await upload(p, local: local[p]!)
                    report.uploaded.append(p)
                case .download:
                    state.entries[p] = try await download(p, remote: remote[p]!)
                    report.downloaded.append(p)
                case .deleteRemote:
                    try await adapter.delete(rpath(p))
                    state.entries[p] = nil
                    report.deletedRemote.append(p)
                case .deleteLocal:
                    try fm.removeItem(at: localRoot.appendingPathComponent(p))
                    state.entries[p] = nil
                    report.deletedLocal.append(p)
                case .conflict:
                    try keepLocalAsConflictCopy(p)
                    state.entries[p] = try await download(p, remote: remote[p]!)
                    report.conflicts.append(p)
                }
            } catch {
                report.errors.append("\(p)：\(error.localizedDescription)")
            }
        }
        saveState(state)
        return report
    }

    // MARK: 動作
    private func rpath(_ p: String) -> String { remoteRoot.isEmpty ? p : remoteRoot + "/" + p }

    private func upload(_ p: String, local l: LocalFile) async throws -> SyncStateEntry {
        let parent = (rpath(p) as NSString).deletingLastPathComponent
        if !parent.isEmpty { try await adapter.ensureDirectory(parent) }
        try await adapter.upload(local: localRoot.appendingPathComponent(p), to: rpath(p))
        let sig = try await adapter.stat(rpath(p))?.signature ?? "unknown"
        return SyncStateEntry(localHash: l.hash, localSize: l.size, localMTime: l.mtime, remoteSignature: sig)
    }

    private func download(_ p: String, remote r: RemoteItem) async throws -> SyncStateEntry {
        let dest = localRoot.appendingPathComponent(p)
        try await adapter.download(remotePath: rpath(p), to: dest)
        let attrs = try fm.attributesOfItem(atPath: dest.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return SyncStateEntry(localHash: try Self.sha256(of: dest), localSize: size,
                              localMTime: mtime, remoteSignature: r.signature)
    }

    private func keepLocalAsConflictCopy(_ p: String) throws {
        let src = localRoot.appendingPathComponent(p)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        let ext = src.pathExtension
        let base = src.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? "\(base).conflict-\(stamp)" : "\(base).conflict-\(stamp).\(ext)"
        try fm.moveItem(at: src, to: src.deletingLastPathComponent().appendingPathComponent(name))
    }

    // MARK: 本機掃描（大小與修改時間沒變就沿用舊 hash，避免每次都重算大檔）
    private func scanLocal(previous: SyncState) throws -> [String: LocalFile] {
        var out: [String: LocalFile] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = fm.enumerator(at: localRoot, includingPropertiesForKeys: keys,
                                     options: [.skipsHiddenFiles]) else { return out }
        let rootPath = localRoot.path
        for case let url as URL in en {
            let rv = try url.resourceValues(forKeys: Set(keys))
            guard rv.isRegularFile == true else { continue }
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(rootPath + "/") else { continue }
            let rel = String(full.dropFirst(rootPath.count + 1)).precomposedStringWithCanonicalMapping
            let size = Int64(rv.fileSize ?? 0)
            let mtime = rv.contentModificationDate?.timeIntervalSince1970 ?? 0
            let hash: String
            if let s = previous.entries[rel], s.localSize == size, s.localMTime == mtime {
                hash = s.localHash
            } else {
                hash = try Self.sha256(of: url)
            }
            out[rel] = LocalFile(path: rel, size: size, mtime: mtime, hash: hash)
        }
        return out
    }

    static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let chunk = try h.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func loadState() -> SyncState {
        guard let d = try? Data(contentsOf: stateURL),
              let s = try? JSONDecoder().decode(SyncState.self, from: d) else { return SyncState() }
        return s
    }

    private func saveState(_ s: SyncState) {
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: stateURL, options: .atomic) }
    }
}
