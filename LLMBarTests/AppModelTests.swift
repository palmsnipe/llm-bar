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

    @Test func statusBarTextPerAccount() {
        let model = freshModel()

        let a = Account(name: "A", provider: .openai, monthlyBudget: 10, enabled: true)
        let b = Account(name: "B", provider: .mistralVibe, enabled: true)
        model.accounts = [a, b]
        model.states = [
            a.id: .loaded(UsageSnapshot(used: 2, limit: 10)),
            b.id: .loading,
        ]

        #expect(model.statusBarText(for: a) == "80%")
        #expect(model.statusBarText(for: b) == "…")

        let disabled = Account(name: "C", provider: .openrouter, enabled: false)
        #expect(model.statusBarText(for: disabled) == "–")
    }

    /// Secondary meters appear in the item text and are named in the tooltip.
    /// The prorated position on the bar: elapsed share of the period.
    @Test func proratedUsedFractionTracksPeriodElapsed() {
        let now = Date()
        let start = now.addingTimeInterval(-10 * 86_400)
        let reset = now.addingTimeInterval(20 * 86_400)

        #expect(abs(proratedUsedFraction(periodStart: start, resetDate: reset, now: now)! - 1.0 / 3) < 0.001)
        #expect(proratedUsedFraction(periodStart: nil, resetDate: reset, now: now) == nil)
        #expect(proratedUsedFraction(periodStart: reset, resetDate: start, now: now) == nil)

        // Fully elapsed period clamps to 1.
        #expect(proratedUsedFraction(periodStart: now.addingTimeInterval(-100),
                                     resetDate: now.addingTimeInterval(-1),
                                     now: now) == 1)
    }

    /// A metric is flagged when its remaining share is below the share of
    /// the period still left — i.e. the quota won't last until the reset.
    @Test func paceFlagsCompareAgainstProratedTime() {
        let model = freshModel()
        let account = Account(name: "A", provider: .mistralVibe, enabled: true)

        // 10 days into a 30-day period: expected remaining share is 2/3.
        let now = Date()
        let snapshot = UsageSnapshot(
            used: 50, limit: 100,
            resetDate: now.addingTimeInterval(20 * 86_400),
            periodStart: now.addingTimeInterval(-10 * 86_400)
        )
        model.accounts = [account]
        model.states = [account.id: .loaded(snapshot)]

        // 50% left vs 66.7% expected: behind pace.
        #expect(model.statusBarPaceFlags(for: account) == [true])

        // 90% left vs 66.7% expected: comfortably ahead.
        model.states[account.id] = .loaded(UsageSnapshot(
            used: 10, limit: 100,
            resetDate: now.addingTimeInterval(20 * 86_400),
            periodStart: now.addingTimeInterval(-10 * 86_400)
        ))
        #expect(model.statusBarPaceFlags(for: account) == [false])

        // No period known: no flag either way.
        model.states[account.id] = .loaded(UsageSnapshot(used: 10, limit: 100))
        #expect(model.statusBarPaceFlags(for: account) == [false])
    }

    /// Secondary meters are flagged independently of the main metric.
    @Test func paceFlagsCoverMetersIndependently() {
        let model = freshModel()
        let account = Account(name: "A", provider: .mistralVibe, enabled: true)
        let now = Date()
        let snapshot = UsageSnapshot(
            used: 10, limit: 100,
            resetDate: now.addingTimeInterval(20 * 86_400),
            periodStart: now.addingTimeInterval(-10 * 86_400),
            meters: [UsageMeter(
                used: 80, limit: 100, unit: .percent, label: "Included API",
                resetDate: now.addingTimeInterval(20 * 86_400),
                periodStart: now.addingTimeInterval(-10 * 86_400)
            )]
        )
        model.accounts = [account]
        model.states = [account.id: .loaded(snapshot)]

        // Main metric ahead of pace, meter behind it.
        #expect(model.statusBarPaceFlags(for: account) == [false, true])
    }

    @Test func statusBarTextIncludesSecondaryMeters() {
        let model = freshModel()
        let account = Account(name: "Vibe", provider: .mistralVibe, enabled: true)
        let snapshot = UsageSnapshot(
            used: 20, limit: 150, label: "monthly plan",
            meters: [UsageMeter(used: 0.47, limit: 15, unit: .currency("USD"),
                                label: "Included API", resetDate: nil)])
        model.accounts = [account]
        model.states = [account.id: .loaded(snapshot)]

        // One line per metric: main percentage, then the meter's.
        #expect(model.statusBarLines(for: account) == ["87%", "97%"])
        #expect(model.statusBarText(for: account) == "87%·97%")
        let tooltip = model.statusBarToolTip(for: account)
        #expect(tooltip.contains("monthly plan: 87% left"))
        #expect(tooltip.contains("Included API: 97% left"))
    }

    @Test func statusBarModeRoundTripsThroughDefaults() {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        let model = AppModel(defaults: defaults, detector: .none)
        #expect(model.statusBarMode == .combined)

        model.statusBarMode = .perAccount
        let reloaded = AppModel(defaults: defaults, detector: .none)
        #expect(reloaded.statusBarMode == .perAccount)
    }

    @Test func brandIconsLoadFromBundleAsTemplates() {
        // NSImage can only decode SVGs on the target OS; this pins the
        // resources phase and the monochrome rendering mode.
        for kind in ProviderKind.allCases {
            let image = BrandIcons.image(for: kind)
            #expect(image != nil)
            #expect(image?.isTemplate == true)
        }
    }
}
