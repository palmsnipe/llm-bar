import Foundation
import Testing
@testable import LLMBar

@MainActor
@Suite
struct AppModelTests {
    private func freshDefaults() -> UserDefaults {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func freshModel() -> AppModel {
        AppModel(defaults: freshDefaults(), detector: .none)
    }

    private func stubbedModel(
        _ defaults: UserDefaults,
        detected: [Account]
    ) -> AppModel {
        AppModel(defaults: defaults, detector: LoginDetector { detected })
    }

    @Test func statusBarShowsLowestRemainingByDefault() {
        let model = freshModel()
        model.displayMode = .lowestRemaining

        let a = Account(name: "A", provider: .openai, monthlyBudget: 10, enabled: true)
        let b = Account(name: "B", provider: .openrouter, enabled: true)
        model.accounts = [a, b]
        model.states = [
            a.id: .loaded(UsageSnapshot(used: 2, limit: 10)),
            b.id: .loaded(UsageSnapshot(used: 4, limit: 5)),
        ]

        #expect(model.statusBarText == "20%")
    }

    @Test func statusBarShowsAverageRemaining() {
        let model = freshModel()
        model.displayMode = .averageRemaining

        let a = Account(name: "A", provider: .openai, monthlyBudget: 10, enabled: true)
        let b = Account(name: "B", provider: .openrouter, enabled: true)
        model.accounts = [a, b]
        model.states = [
            a.id: .loaded(UsageSnapshot(used: 2, limit: 10)),
            b.id: .loaded(UsageSnapshot(used: 4, limit: 5)),
        ]

        #expect(model.statusBarText == "50%")
    }

    @Test func disabledAndFailedAccountsAreIgnored() {
        let model = freshModel()
        model.displayMode = .lowestRemaining

        let a = Account(name: "A", provider: .openai, monthlyBudget: 10, enabled: true)
        let disabled = Account(name: "Disabled", provider: .openrouter, enabled: false)
        let failed = Account(name: "Failed", provider: .mistral, enabled: true)
        model.accounts = [a, disabled, failed]
        model.states = [
            a.id: .loaded(UsageSnapshot(used: 8, limit: 10)),
            failed.id: .failed("boom"),
        ]

        #expect(model.statusBarText == "20%")
    }

    @Test func emptyModelShowsPlaceholder() {
        let model = freshModel()
        #expect(model.statusBarText == "–")
    }

    @Test func accountsPersistAcrossInstances() {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        let model = AppModel(defaults: defaults, detector: .none)
        let account = Account(name: "Persisted", provider: .chatgpt, enabled: true)
        model.accounts = [account]

        let reloaded = AppModel(defaults: defaults, detector: .none)
        #expect(reloaded.accounts.map(\.name) == ["Persisted"])
        #expect(reloaded.accounts.first?.provider == .chatgpt)
    }

    @Test func detectedLoginsBecomeAccountsOnce() {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        let codex = Account(name: "ChatGPT (Codex)", provider: .chatgpt,
                            enabled: true, autoDetected: true)
        let model = stubbedModel(defaults, detected: [codex])
        #expect(model.accounts.map(\.provider) == [.chatgpt])

        // A second launch must not duplicate the auto-added account.
        let reloaded = stubbedModel(defaults, detected: [codex])
        #expect(reloaded.accounts.filter { $0.provider == .chatgpt }.count == 1)
    }

    @Test func removedAutoAccountsAreNotReadded() {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        let codex = Account(name: "ChatGPT (Codex)", provider: .chatgpt,
                            enabled: true, autoDetected: true)
        let model = stubbedModel(defaults, detected: [codex])
        guard let account = model.accounts.first else {
            Issue.record("expected the detected account to exist")
            return
        }
        model.removeAccount(account)

        let reloaded = stubbedModel(defaults, detected: [codex])
        #expect(reloaded.accounts.isEmpty)
    }
}
