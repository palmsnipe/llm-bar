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
        AppModel(defaults: freshDefaults())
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

        let model = AppModel(defaults: defaults)
        let account = Account(name: "Persisted", provider: .chatgpt, enabled: true)
        model.accounts = [account]

        let reloaded = AppModel(defaults: defaults)
        #expect(reloaded.accounts.map(\.name) == ["Persisted"])
        #expect(reloaded.accounts.first?.provider == .chatgpt)
    }
}
