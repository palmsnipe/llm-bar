import Foundation

/// Detects local CLI logins and returns ready-to-use accounts for them.
struct LoginDetector: Sendable {
    var detect: @Sendable () -> [Account]

    static let standard = LoginDetector {
        var accounts: [Account] = []
        if FileManager.default.fileExists(atPath: ProviderClient.defaultCodexAuthURL().path) {
            accounts.append(Account(name: "ChatGPT (Codex)", provider: .chatgpt,
                                     enabled: true, autoDetected: true))
        }
        if ProviderClient.mistralVibeAPIKey() != nil {
            accounts.append(Account(name: "Mistral (Vibe)", provider: .mistralVibe,
                                     enabled: true, autoDetected: true))
        }
        return accounts
    }

    /// A detector that never finds anything; used by tests.
    static let none = LoginDetector { [] }
}
