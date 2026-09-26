import Foundation
import Testing
@testable import LLMBar

/// Serialized: several tests register the same wham/usage route.
@Suite(.serialized)
struct ChatGPTTests {
    private func writeAuthFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmbar-tests-\(UUID().uuidString).json")
        try #"""
        {"tokens":{"access_token":"codex-oauth-token","refresh_token":"r","account_id":"acc-123"}}
        """#.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func bindingConstraintIsTheTighterWindow() async throws {
        Fixtures.activate()
        let resetAt = Date().addingTimeInterval(3600).timeIntervalSince1970
        let weeklyResetAt = resetAt + 604_800
        Fixtures.route("/backend-api/wham/usage") { request in
            #expect(request.url!.host == "chatgpt.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer codex-oauth-token")
            #expect(request.value(forHTTPHeaderField: "chatgpt-account-id") == "acc-123")
            return Fixtures.ok("""
            {"plan_type":"pro","rate_limit":{
              "primary_window":{"used_percent":25.0,"reset_at":\(resetAt),"limit_window_seconds":18000},
              "secondary_window":{"used_percent":80.0,"reset_at":\(resetAt + 604_800),"limit_window_seconds":604800}
            }}
            """)
        }

        let snapshot = try await ProviderClient.fetchChatGPT(authFileURL: try writeAuthFile())

        // The binding constraint is the window closer to its limit: here the
        // weekly window (80% used), not the 5-hour one (25% used).
        #expect(snapshot.used == 80)
        #expect(snapshot.limit == 100)
        #expect(snapshot.remainingPercent == 20)
        #expect(snapshot.label == "weekly window")
        #expect(snapshot.unit == .percent)
        #expect(abs(snapshot.resetDate!.timeIntervalSince1970 - weeklyResetAt) < 10)

        // The non-binding window renders as a secondary meter.
        #expect(snapshot.meters.count == 1)
        let fiveHour = snapshot.meters.first!
        #expect(fiveHour.label == "5h window")
        #expect(fiveHour.used == 25)
        #expect(fiveHour.remainingPercent == 75)
        #expect(fiveHour.unit == .percent)
    }

    @Test func fallsBackToSecondaryWindow() async throws {
        Fixtures.activate()
        Fixtures.route("/backend-api/wham/usage") { _ in
            Fixtures.ok("""
            {"plan_type":"pro","rate_limit":{
              "primary_window":null,
              "secondary_window":{"used_percent":100.0,"reset_after_seconds":7200,"limit_window_seconds":604800}
            }}
            """)
        }

        let snapshot = try await ProviderClient.fetchChatGPT(authFileURL: try writeAuthFile())

        #expect(snapshot.used == 100)
        #expect(snapshot.remainingPercent == 0)
        #expect(snapshot.label == "weekly window")
    }

    /// Pro plans currently report the weekly quota in the primary slot with
    /// no 5-hour window; the label must come from the window duration, not
    /// from the slot position.
    @Test func weeklyOnlyProPlanIsNotLabeledAsFiveHour() async throws {
        Fixtures.activate()
        let resetAt = Date().addingTimeInterval(86_400).timeIntervalSince1970
        Fixtures.route("/backend-api/wham/usage") { _ in
            Fixtures.ok("""
            {"plan_type":"pro","rate_limit":{
              "primary_window":{"used_percent":42.0,"reset_at":\(resetAt),"limit_window_seconds":604800},
              "secondary_window":null
            }}
            """)
        }

        let snapshot = try await ProviderClient.fetchChatGPT(authFileURL: try writeAuthFile())

        #expect(snapshot.used == 42)
        #expect(snapshot.label == "weekly window")
        #expect(snapshot.meters.isEmpty)
    }

    @Test func missingCodexLoginIsReported() async {
        Fixtures.activate()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmbar-tests-missing-\(UUID().uuidString).json")

        await #expect(throws: ProviderError.missingLogin) {
            _ = try await ProviderClient.fetchChatGPT(authFileURL: missing)
        }
    }

    @Test func noWindowsIsAnError() async throws {
        Fixtures.activate()
        Fixtures.route("/backend-api/wham/usage") { _ in
            Fixtures.ok(#"{"plan_type":"pro","rate_limit":null}"#)
        }

        await #expect(throws: ProviderError.noUsageData(provider: "ChatGPT (Codex)")) {
            _ = try await ProviderClient.fetchChatGPT(authFileURL: try writeAuthFile())
        }
    }
}

@Suite
struct UsageSnapshotTests {
    @Test func clamping() {
        var snapshot = UsageSnapshot(used: 120, limit: 100)
        #expect(snapshot.remainingFraction == 0)
        #expect(snapshot.remainingPercent == 0)
        #expect(snapshot.usedFraction == 1)

        snapshot = UsageSnapshot(used: -5, limit: 100)
        #expect(snapshot.remainingPercent == 100)
        #expect(snapshot.usedFraction == 0)

        snapshot = UsageSnapshot(used: 1, limit: 0)
        #expect(snapshot.remainingFraction == 0)
        #expect(snapshot.usedFraction == 1)
    }

    /// Small amounts under larger limits keep their cents; the fraction
    /// digits follow the values, not the limit.
    @Test func usedTextKeepsCentsForSmallAmounts() {
        let text = UsageUnit.currency("USD").usedText(used: 0.47, limit: 15)
        #expect(text == "$0.47 of $15 used", "actual: \(text)")

        let whole = UsageUnit.currency("USD").usedText(used: 9.78, limit: 150)
        #expect(whole == "$9.78 of $150 used", "actual: \(whole)")

        let large = UsageUnit.currency("USD").usedText(used: 120, limit: 150)
        #expect(large == "$120 of $150 used")

        let percent = UsageUnit.percent.usedText(used: 42, limit: 100)
        #expect(percent == "42% of the window used")
    }

    @Test func meterMath() {
        let meter = UsageMeter(used: 0.47, limit: 15, unit: .currency("USD"),
                               label: "Included API", resetDate: nil)
        #expect(meter.usedFraction > 0.03)
        #expect(meter.remainingPercent == 97)
    }
}
