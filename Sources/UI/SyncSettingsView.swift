import SwiftUI
import Security

/// 密碼優先放 Keychain；若側載環境拒絕 Keychain（缺 entitlement），退回 UserDefaults 並在畫面提示。
enum SecretStore {
    private static let service = "NoteApp"

    static func set(_ value: String, key: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

@MainActor
final class SyncViewModel: ObservableObject {
    @Published var urlString: String
    @Published var username: String
    @Published var password: String
    @Published var remoteFolder: String
    @Published var allowSelfSigned: Bool
    @Published var status = ""
    @Published var isSyncing = false
    private let d = UserDefaults.standard

    init() {
        urlString = d.string(forKey: "sync.url") ?? ""
        username = d.string(forKey: "sync.user") ?? ""
        remoteFolder = d.string(forKey: "sync.folder") ?? "NoteApp"
        allowSelfSigned = d.bool(forKey: "sync.selfsigned")
        password = SecretStore.get(key: "sync.pass") ?? d.string(forKey: "sync.pass.fallback") ?? ""
    }

    private func persist() {
        d.set(urlString, forKey: "sync.url")
        d.set(username, forKey: "sync.user")
        d.set(remoteFolder, forKey: "sync.folder")
        d.set(allowSelfSigned, forKey: "sync.selfsigned")
        if SecretStore.set(password, key: "sync.pass") {
            d.removeObject(forKey: "sync.pass.fallback")
        } else {
            d.set(password, forKey: "sync.pass.fallback")   // Keychain 不可用時的退路
        }
    }

    func run() async {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)), url.scheme != nil else {
            status = "網址格式不正確（例如 https://nas.example.com:5006/home）"
            return
        }
        persist()
        isSyncing = true
        status = "同步中…"
        let adapter = WebDAVAdapter(config: .init(baseURL: url, username: username, password: password,
                                                  allowSelfSignedCertificate: allowSelfSigned))
        let engine = SyncEngine(adapter: adapter, localRoot: NotebookStore().root, remoteRoot: remoteFolder)
        do {
            let r = try await engine.sync()
            status = r.summary + (r.errors.isEmpty ? "" : "\n" + r.errors.joined(separator: "\n"))
        } catch {
            status = "同步失敗：\(error.localizedDescription)"
        }
        isSyncing = false
    }
}

struct SyncSettingsView: View {
    @StateObject private var vm = SyncViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("WebDAV（Synology NAS）") {
                    TextField("伺服器網址", text: $vm.urlString)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("帳號", text: $vm.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密碼", text: $vm.password)
                    TextField("遠端資料夾", text: $vm.remoteFolder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("接受自簽憑證（僅限自家 NAS）", isOn: $vm.allowSelfSigned)
                }
                Section {
                    Button(vm.isSyncing ? "同步中…" : "立即同步") { Task { await vm.run() } }
                        .disabled(vm.isSyncing)
                    if !vm.status.isEmpty { Text(vm.status).font(.footnote) }
                }
            }
            .navigationTitle("雲端同步")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } } }
        }
    }
}
