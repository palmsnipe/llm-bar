import Foundation
import Testing
@testable import LLMBar

@Suite(.serialized)
struct MistralVibeTests {
    private func account() -> Account {
        Account(name: "Vibe", provider: .mistralVibe, enabled: true)
    }

    @Test func monthlyPercentageFromWhoami() async throws {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { request in
            #expect(request.url!.host == "console.mistral.ai")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer vibe-key")
            return Fixtures.ok("""
            {"plan_type":"pro","plan_name":"Pro","monthly_usage_percent":40.0,
             "organization_kind":"personal","prompt_switching_to_pro_plan":false}
            """)
        }

        let snapshot = try await ProviderClient.fetch(account: account(), apiKey: "vibe-key")

        #expect(snapshot.used == 40)
        #expect(snapshot.limit == 100)
        #expect(snapshot.remainingPercent == 60)
        #expect(snapshot.unit == .percent)
        #expect(snapshot.label == "monthly plan")
        #expect(snapshot.resetDate != nil)
    }

    @Test func percentageFromBillingEndpointWhenWhoamiHasNone() async throws {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { _ in
            Fixtures.ok(#"{"plan_type":"pro","plan_name":"Pro"}"#)
        }
        Fixtures.route("/api/billing/v2/vibe-usage") { _ in
            Fixtures.ok(#"{"data":[{"date":"2026-09-24","used_percent":25.5}]}"#)
        }

        let snapshot = try await ProviderClient.fetch(account: account(), apiKey: "vibe-key")

        #expect(snapshot.used == 25.5)
        #expect(snapshot.remainingPercent == 75)
    }

    @Test func missingLoginIsReportedWithoutNetwork() async {
        await #expect(throws: ProviderError.missingLogin) {
            _ = try await ProviderClient.fetchMistralVibe(apiKey: nil)
        }
    }

    @Test func unrecognizedResponseSurfacesBodySnippet() async {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { _ in
            Fixtures.ok(#"{"plan_type":"pro","plan_name":"Pro","credits_left":12}"#)
        }
        Fixtures.route("/api/billing/v2/vibe-usage") { _ in
            Fixtures.ok(#"{"data":{"status":"no_usage_reported"}}"#)
        }

        do {
            _ = try await ProviderClient.fetch(account: account(), apiKey: "vibe-key")
            Issue.record("expected an error")
        } catch let error as ProviderError {
            guard case let .unexpectedFormat(provider, body) = error else {
                Issue.record("expected .unexpectedFormat, got \(error)")
                return
            }
            #expect(provider == "Mistral (Vibe)")
            #expect(body.contains("plan_name"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func vibeKeyIsReadFromDotenv() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmbar-vibe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "# Comment\nMISTRAL_API_KEY=\"vibe-test-key\"\nOTHER_VAR=1\n"
            .write(to: home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)

        #expect(ProviderClient.mistralVibeAPIKey(vibeHome: home) == "vibe-test-key")
        #expect(ProviderClient.mistralVibeAPIKey(
            vibeHome: home.appendingPathComponent("missing")) == nil)
    }
}
