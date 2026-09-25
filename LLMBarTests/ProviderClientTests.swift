import Foundation
import Testing
@testable import LLMBar

private func account(_ provider: ProviderKind, budget: Double? = nil) -> Account {
    Account(name: "Test \(provider.rawValue)", provider: provider, monthlyBudget: budget)
}

/// Serialized: two tests register the same OpenAI costs route.
@Suite(.serialized)
struct OpenAITests {
    @Test func monthToDateSpendAgainstBudget() async throws {
        Fixtures.activate()
        Fixtures.route("/v1/organization/costs") { request in
            #expect(request.url!.host == "api.openai.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-admin-test")
            return Fixtures.ok("""
            {"object":"list","data":[
              {"start_time":1,"end_time":2,"results":[{"line_item":"gpt-4o","amount":{"value":12.5,"currency":"usd"}}]},
              {"start_time":2,"end_time":3,"results":[{"line_item":"gpt-4o","amount":{"value":7.5,"currency":"usd"}}]}
            ]}
            """)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.openai, budget: 50), apiKey: "sk-admin-test")

        #expect(snapshot.used == 20)
        #expect(snapshot.limit == 50)
        #expect(snapshot.remainingPercent == 60)
        #expect(snapshot.resetDate != nil)
        if case let .currency(code) = snapshot.unit {
            #expect(code == "usd" || code == "USD")
        } else {
            Issue.record("expected currency unit")
        }
    }

    @Test func missingBudgetIsReported() async {
        await #expect(throws: ProviderError.missingBudget) {
            _ = try await ProviderClient.fetch(account: account(.openai), apiKey: "sk-admin-test")
        }
    }

    @Test func unauthorizedKeySurfacesHTTPError() async {
        Fixtures.activate()
        Fixtures.route("/v1/organization/costs") { _ in (401, #"{"error":{"message":"bad key"}}"#) }

        do {
            _ = try await ProviderClient.fetch(account: account(.openai, budget: 10), apiKey: "wrong")
            Issue.record("expected an error")
        } catch let error as ProviderError {
            guard case let .http(status, provider, _) = error else {
                Issue.record("expected .http, got \(error)")
                return
            }
            #expect(status == 401)
            #expect(provider == "OpenAI")
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }
}

@Suite
struct AnthropicTests {
    @Test func monthToDateSpendAgainstBudget() async throws {
        Fixtures.activate()
        Fixtures.route("/v1/organizations/cost_report") { request in
            #expect(request.url!.host == "api.anthropic.com")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-admin-test")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            return Fixtures.ok("""
            {"has_more":false,"next_page":null,"data":[{"spend":3.25,"date":"2026-09-01"},{"spend":1.75,"date":"2026-09-02"}]}
            """)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.anthropic, budget: 10), apiKey: "sk-ant-admin-test")

        #expect(snapshot.used == 5)
        #expect(snapshot.remainingPercent == 50)
        #expect(snapshot.resetDate != nil)
    }
}

@Suite(.serialized)
struct MistralTests {
    @Test func spendAgainstOrganizationLimit() async throws {
        Fixtures.activate()
        Fixtures.route("/v1/admin/usage") { _ in
            Fixtures.ok("""
            {"usage":{"chat":{"amount":2.5,"requests":10},"completion":{"amount":1.5,"requests":4}},"currency":"EUR","period":{"start_date":"2026-09-01","end_date":"2026-09-30"}}
            """)
        }
        Fixtures.route("/v1/admin/spend-limit") { _ in
            Fixtures.ok(#"{"amount":20,"no_monthly_limit":false}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.mistral), apiKey: "admin-key")

        #expect(snapshot.used == 4)
        #expect(snapshot.limit == 20)
        #expect(snapshot.remainingPercent == 80)
        if case let .currency(code) = snapshot.unit {
            #expect(code == "EUR")
        } else {
            Issue.record("expected currency unit")
        }
    }

    @Test func fallsBackToManualBudgetWithoutLimit() async throws {
        Fixtures.activate()
        Fixtures.route("/v1/admin/usage") { _ in
            Fixtures.ok(#"{"usage":{"chat":{"amount":2.0}},"currency":"EUR"}"#)
        }
        Fixtures.route("/v1/admin/spend-limit") { _ in
            Fixtures.ok(#"{"no_monthly_limit":true}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.mistral, budget: 8), apiKey: "admin-key")

        #expect(snapshot.limit == 8)
        #expect(snapshot.remainingPercent == 75)
    }
}

@Suite(.serialized)
struct OpenRouterTests {
    @Test func keySpendingCapWithMonthlyReset() async throws {
        Fixtures.activate()
        Fixtures.route("/api/v1/key") { request in
            #expect(request.url!.host == "openrouter.ai")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-v1-test")
            return Fixtures.ok("""
            {"data":{"label":"main","limit":30,"limit_reset":"monthly","limit_remaining":12,"usage":18.0}}
            """)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.openrouter), apiKey: "sk-or-v1-test")

        #expect(snapshot.used == 18)
        #expect(snapshot.limit == 30)
        #expect(snapshot.remainingPercent == 40)
        #expect(snapshot.resetDate != nil)
    }

    @Test func creditsFallbackWithoutKeyCap() async throws {
        Fixtures.activate()
        Fixtures.route("/api/v1/key") { _ in
            Fixtures.ok(#"{"data":{"label":"main","limit":null,"limit_reset":null,"limit_remaining":null,"usage":4.0}}"#)
        }
        Fixtures.route("/api/v1/credits") { _ in
            Fixtures.ok(#"{"data":{"total_credits":10,"total_usage":4.0}}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(.openrouter), apiKey: "sk-or-v1-test")

        #expect(snapshot.used == 4)
        #expect(snapshot.limit == 10)
        #expect(snapshot.remainingPercent == 60)
        #expect(snapshot.resetDate == nil)
    }
}
