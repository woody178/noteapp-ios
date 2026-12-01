import Foundation

/// WebDAV 適配器（Synology NAS：套件中心安裝 WebDAV Server，HTTPS 預設 port 5006）。
final class WebDAVAdapter: NSObject, StorageAdapter, URLSessionDelegate {
    struct Config {
        var baseURL: URL
        var username: String
        var password: String
        /// NAS 自簽憑證時才打開（會略過伺服器憑證驗證，僅限自家內網使用）
        var allowSelfSignedCertificate = false
    }

    private let config: Config
    private let basePath: String
    private var knownDirs = Set<String>()
    private lazy var session: URLSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    init(config: Config) {
        self.config = config
        var p = config.baseURL.path
        while p.hasSuffix("/") { p.removeLast() }
        self.basePath = p
    }

    // MARK: URL / Request helpers
    private func url(for path: String, isDirectory: Bool = false) -> URL {
        var u = config.baseURL
        for seg in path.split(separator: "/") { u.appendPathComponent(String(seg)) }
        if isDirectory, !u.absoluteString.hasSuffix("/"), let withSlash = URL(string: u.absoluteString + "/") {
            return withSlash
        }
        return u
    }

    private func request(_ url: URL, method: String, headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 60
        let token = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        r.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        return r
    }

    private func relativePath(fromHref href: String) -> String {
        var path: String
        if let u = URL(string: href), u.scheme != nil { path = u.path }
        else { path = href.removingPercentEncoding ?? href }
        if path.hasPrefix(basePath) { path.removeFirst(basePath.count) }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .precomposedStringWithCanonicalMapping
    }

    private func normalized(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).precomposedStringWithCanonicalMapping
    }

    // MARK: PROPFIND
    private func propfind(_ path: String, depth: Int) async throws -> [RemoteItem]? {
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop>
        <d:getetag/><d:getcontentlength/><d:getlastmodified/><d:resourcetype/>
        </d:prop></d:propfind>
        """
        var req = request(url(for: path, isDirectory: true), method: "PROPFIND",
                          headers: ["Depth": "\(depth)", "Content-Type": "application/xml; charset=utf-8"])
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw StorageError.badResponse }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 207 || http.statusCode == 200 else {
            throw StorageError.http(http.statusCode, "PROPFIND \(path)")
        }
        let parser = PropfindParser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.delegate = parser
        guard xml.parse() else { throw StorageError.badResponse }
        return parser.entries.map {
            RemoteItem(path: relativePath(fromHref: $0.href), isDirectory: $0.isDir,
                       size: $0.size, etag: $0.etag, modified: $0.modified)
        }
    }

    // MARK: StorageAdapter
    func stat(_ path: String) async throws -> RemoteItem? {
        guard let items = try await propfind(path, depth: 0) else { return nil }
        return items.first
    }

    func ensureDirectory(_ path: String) async throws {
        var current = ""
        for seg in normalized(path).split(separator: "/") {
            current += (current.isEmpty ? "" : "/") + seg
            if knownDirs.contains(current) { continue }
            if try await stat(current) == nil {
                let (_, resp) = try await session.data(for: request(url(for: current, isDirectory: true), method: "MKCOL"))
                guard let http = resp as? HTTPURLResponse else { throw StorageError.badResponse }
                guard [200, 201, 405].contains(http.statusCode) else {
                    throw StorageError.http(http.statusCode, "MKCOL \(current)")
                }
            }
            knownDirs.insert(current)
        }
    }

    func listRecursive(_ dir: String) async throws -> [RemoteItem] {
        var result: [RemoteItem] = []
        var queue = [normalized(dir)]
        while let d = queue.popLast() {
            guard let items = try await propfind(d, depth: 1) else { continue }
            for it in items where it.path != d {
                result.append(it)
                if it.isDirectory { queue.append(it.path) }
            }
        }
        return result
    }

    func upload(local: URL, to remotePath: String) async throws {
        let req = request(url(for: remotePath), method: "PUT")
        let (_, resp) = try await session.upload(for: req, fromFile: local)
        guard let http = resp as? HTTPURLResponse else { throw StorageError.badResponse }
        guard [200, 201, 204].contains(http.statusCode) else {
            throw StorageError.http(http.statusCode, "PUT \(remotePath)")
        }
    }

    func download(remotePath: String, to local: URL) async throws {
        let (tmp, resp) = try await session.download(for: request(url(for: remotePath), method: "GET"))
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw StorageError.http((resp as? HTTPURLResponse)?.statusCode ?? -1, "GET \(remotePath)")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: local.path) { try fm.removeItem(at: local) }
        try fm.moveItem(at: tmp, to: local)
    }

    func delete(_ remotePath: String) async throws {
        let (_, resp) = try await session.data(for: request(url(for: remotePath), method: "DELETE"))
        guard let http = resp as? HTTPURLResponse else { throw StorageError.badResponse }
        guard [200, 204, 404].contains(http.statusCode) else {
            throw StorageError.http(http.statusCode, "DELETE \(remotePath)")
        }
    }

    // MARK: URLSessionDelegate（自簽憑證）
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if config.allowSelfSignedCertificate,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

// MARK: - PROPFIND XML 解析
final class PropfindParser: NSObject, XMLParserDelegate {
    struct Entry { var href = ""; var etag: String?; var size: Int64 = 0; var modified: Date?; var isDir = false }
    private(set) var entries: [Entry] = []
    private var cur: Entry?
    private var text = ""

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        text = ""
        if name == "response" { cur = Entry() }
        if name == "collection" { cur?.isDir = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": cur?.href = t
        case "getetag": cur?.etag = t
        case "getcontentlength": cur?.size = Int64(t) ?? 0
        case "getlastmodified": cur?.modified = Self.httpDate.date(from: t)
        case "response":
            if let c = cur { entries.append(c) }
            cur = nil
        default: break
        }
    }
}
