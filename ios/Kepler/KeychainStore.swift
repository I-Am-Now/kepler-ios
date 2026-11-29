import Foundation
import Observation
import Security

enum KeychainStore {
    private static let service = "dev.kepler.ios.bridge"
    private static let tokenAccount = "bearer-token"

    static func loadToken() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return token
    }

    static func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }
}

@MainActor
@Observable
final class AppSettings {
    static let defaultBridgeURL = "https://your-mac.your-tailnet.ts.net:8788"
    static let defaultModelName = "Gemini 4 Neon (High)"
    static let defaultExecutionMode = "standard"
    static let defaultWorkspacePath = ""

    var bridgeURL: String {
        didSet { UserDefaults.standard.set(bridgeURL, forKey: "kepler.bridgeURL") }
    }

    var bearerToken: String {
        didSet { KeychainStore.saveToken(bearerToken) }
    }

    var selectedModel: String {
        didSet { UserDefaults.standard.set(selectedModel, forKey: "kepler.selectedModel") }
    }

    var executionMode: String {
        didSet { UserDefaults.standard.set(executionMode, forKey: "kepler.executionMode") }
    }

    var useSandbox: Bool {
        didSet { UserDefaults.standard.set(useSandbox, forKey: "kepler.useSandbox") }
    }

    var pinnedProjectPaths: [String] {
        didSet { UserDefaults.standard.set(pinnedProjectPaths, forKey: "kepler.pinnedProjects") }
    }

    init() {
        self.bridgeURL = UserDefaults.standard.string(forKey: "kepler.bridgeURL") ?? Self.defaultBridgeURL
        self.bearerToken = KeychainStore.loadToken()
        self.selectedModel = UserDefaults.standard.string(forKey: "kepler.selectedModel") ?? Self.defaultModelName
        self.executionMode = UserDefaults.standard.string(forKey: "kepler.executionMode") ?? Self.defaultExecutionMode
        if UserDefaults.standard.object(forKey: "kepler.useSandbox") == nil {
            self.useSandbox = true
        } else {
            self.useSandbox = UserDefaults.standard.bool(forKey: "kepler.useSandbox")
        }
        self.pinnedProjectPaths = UserDefaults.standard.stringArray(forKey: "kepler.pinnedProjects") ?? []
    }

    var normalizedBaseURL: URL? {
        var raw = bridgeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        if !raw.hasPrefix("http://") && !raw.hasPrefix("https://") {
            raw = "https://" + raw
        }
        return URL(string: raw)
    }

    func isPinned(_ path: String) -> Bool {
        pinnedProjectPaths.contains(path)
    }

    func togglePin(_ path: String) {
        if let idx = pinnedProjectPaths.firstIndex(of: path) {
            pinnedProjectPaths.remove(at: idx)
        } else {
            pinnedProjectPaths.insert(path, at: 0)
        }
    }

    static func modeDisplayName(_ mode: String) -> String {
        switch mode {
        case "plan": return "Plan Only"
        case "accept-edits": return "Accept Edits"
        default: return "Standard"
        }
    }
}
