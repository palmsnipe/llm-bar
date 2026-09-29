import Foundation
import Testing
@testable import LLMBar

@Suite(.serialized)
struct MistralVibeTests {
    private func account() -> Account {
        Account(name: "Vibe", provider: .mistralVibe, enabled: true)
    }

    private let adminAccount = Account(name: "Admin", provider: .mistral, enabled: true)

    /// The Admin API provider and the Vibe provider share the /v1/admin
    /// endpoints, so their tests live in this one serialized suite.
    @Test func adminAPIReportsSpendAgainstOrganizationLimit() async throws {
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
            account: adminAccount, apiKey: "admin-key")

        #expect(snapshot.used == 4)
        #expect(snapshot.limit == 20)
        #expect(snapshot.remainingPercent == 80)
        if case let .currency(code) = snapshot.unit {
            #expect(code == "EUR")
        } else {
            Issue.record("expected currency unit")
        }
    }

    @Test func adminAPIFallsBackToManualBudgetWithoutLimit() async throws {
        Fixtures.activate()
        Fixtures.route("/v1/admin/usage") { _ in
            Fixtures.ok(#"{"usage":{"chat":{"amount":2.0}},"currency":"EUR"}"#)
        }
        Fixtures.route("/v1/admin/spend-limit") { _ in
            Fixtures.ok(#"{"no_monthly_limit":true}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: Account(name: "Admin", provider: .mistral,
                             monthlyBudget: 8, enabled: true),
            apiKey: "admin-key")

        #expect(snapshot.limit == 8)
        #expect(snapshot.remainingPercent == 75)
    }

    /// A Vibe key with Admin API access reads usage without any cookie.
    @Test func adminCapableVibeKeyNeedsNoConsoleSession() async throws {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { _ in
            Fixtures.ok(#"{"plan_type":"education","plan_name":"Education"}"#)
        }
        Fixtures.route("/v1/admin/usage") { _ in
            Fixtures.ok("""
            {"usage":{"chat":{"amount":2.5},"completion":{"amount":1.5}},"currency":"EUR"}
            """)
        }
        Fixtures.route("/v1/admin/spend-limit") { _ in
            Fixtures.ok(#"{"amount":20,"no_monthly_limit":false}"#)
        }

        let snapshot = try await ProviderClient.fetch(account: account(), apiKey: "vibe-key")

        #expect(abs(snapshot.used - 4) < 0.001)
        #expect(snapshot.limit == 20)
        #expect(snapshot.label == "monthly plan")
    }

    private let trPCBody = """
    [{"result":{"data":{"json":{"usage_percentage":40.0,
    "reset_at":"2026-10-01T00:00:00Z","payg_enabled":false}}}}]
    """

    /// Builds the same HTML the subscription page ships: the allowance
    /// object wrapped in a Next.js flight push chunk.
    private func subscriptionHTML(
        apiUsed: Double = 0.47, apiTotal: Double = 15,
        vibeUsed: Double = 9.78, vibeTotal: Double = 150,
        resetAt: String = "2026-10-01T00:00:00Z"
    ) throws -> String {
        let apiPercentage = apiUsed / apiTotal * 100
        let vibePercentage = vibeUsed / vibeTotal * 100
        let budgetJSON = """
        {"api_budget":{"usage_percentage":\(apiPercentage),"initial_budget":\(apiTotal),\
        "currency":"USD","reset_at":"\(resetAt)"},\
        "vibe_budget":{"usage_percentage":\(vibePercentage),"initial_budget":\(vibeTotal),\
        "currency":"USD","reset_at":"\(resetAt)"}}
        """
        let chunk = "9:{\"budget\":" + budgetJSON + "}"
        let pushData = try JSONSerialization.data(withJSONObject: [1, chunk])
        return "<script>self.__next_f.push(\(String(data: pushData, encoding: .utf8)!))</script>"
    }

    @Test func subscriptionAllowancesAreTheRichestSource() async throws {
        Fixtures.activate()
        let html = try subscriptionHTML()
        Fixtures.route("/subscription") { request in
            #expect(request.url!.host == "admin.mistral.ai")
            #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("ory_session_admin=abc") == true)
            return Fixtures.ok(html)
        }
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in
            Issue.record("the tRPC endpoint should not be reached when the subscription page parses")
            return Fixtures.ok(trPCBody)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(),
            apiKey: nil,
            consoleCookies: "ory_session_admin=abc; csrftoken=csrf-token-1")

        #expect(abs(snapshot.used - 9.78) < 0.01)
        #expect(snapshot.limit == 150)
        #expect(snapshot.remainingPercent == 93)
        if case let .currency(code) = snapshot.unit {
            #expect(code == "USD")
        } else {
            Issue.record("expected currency unit")
        }
        #expect(snapshot.label == "monthly plan")
        let expectedReset = ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z")!
        #expect(snapshot.resetDate == expectedReset)

        // The included API allowance renders as a second meter.
        #expect(snapshot.meters.count == 1)
        let apiMeter = snapshot.meters.first!
        #expect(apiMeter.label == "Included API")
        #expect(abs(apiMeter.used - 0.47) < 0.01)
        #expect(apiMeter.limit == 15)
        #expect(apiMeter.remainingPercent == 97)
        #expect(apiMeter.resetDate == expectedReset)
    }

    @Test func percentageEndpointIsFallbackWhenSubscriptionHasNoBudget() async throws {
        Fixtures.activate()
        Fixtures.route("/subscription") { _ in
            Fixtures.ok("<html><script>self.__next_f.push([1,\"3:no budget here\"])</script></html>")
        }
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in
            Fixtures.ok(trPCBody)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(),
            apiKey: nil,
            consoleCookies: "ory_session_admin=abc; csrftoken=t")
        #expect(snapshot.used == 40)
        #expect(snapshot.unit == .percent)
    }

    @Test func subscriptionBudgetParsingHandlesFlightChunks() throws {
        let html = try subscriptionHTML(apiUsed: 0.47, vibeUsed: 9.78)
        let budgets = ProviderClient.parseSubscriptionBudgets(html: html)

        #expect(abs((budgets?.api?.usedAmount ?? -1) - 0.47) < 0.01)
        #expect(budgets?.api?.initialBudget == 15)
        #expect(abs((budgets?.vibe?.usedAmount ?? -1) - 9.78) < 0.01)
        #expect(budgets?.vibe?.initialBudget == 150)
        #expect(budgets?.vibe?.currency == "USD")
        #expect(budgets?.vibe?.resetAt != nil)
    }

    @Test func resetWithFractionalSecondsIsParsed() async throws {
        Fixtures.activate()
        Fixtures.route("/subscription") { _ in (404, "not found") }
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in
            Fixtures.ok(#"[{"result":{"data":{"json":{"usage_percentage":10.0,"reset_at":"2026-10-01T00:00:00.123Z"}}}}]"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc; csrftoken=t")
        #expect(snapshot.used == 10)
        #expect(snapshot.resetDate != nil)
    }

    @Test func cookiesWithoutSessionAreRejected() async {
        await #expect(throws: ProviderError.incompleteConsoleSession) {
            _ = try await ProviderClient.fetch(
                account: account(), apiKey: nil, consoleCookies: "csrftoken=only")
        }
    }

    /// csrftoken is session-scoped and often absent from a DevTools copy; the
    /// session cookie alone must be enough (X-CSRFToken is then omitted).
    @Test func sessionOnlyCookiesWorkWithoutCSRFTokenHeader() async throws {
        Fixtures.activate()
        Fixtures.route("/subscription") { _ in (404, "not found") }
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { request in
            #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == nil)
            return Fixtures.ok(trPCBody)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc; csrf_token_x=1")
        #expect(snapshot.used == 40)
        #expect(snapshot.unit == .percent)
    }

    @Test func rejectedSessionSurfacesActionableError() async {
        Fixtures.activate()
        Fixtures.route("/subscription") { _ in (401, #"{"detail":"Unauthorized"}"#) }

        await #expect(throws: ProviderError.consoleSessionRejected) {
            _ = try await ProviderClient.fetch(
                account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc; csrftoken=old")
        }
    }

    /// Without a console session and without Admin API access, a valid key
    /// still validates the account through whoami, then asks for the session.
    @Test func validKeyWithoutCookiesRequestsConsoleSession() async throws {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer vibe-key")
            return Fixtures.ok(#"{"plan_type":"pro","plan_name":"Pro"}"#)
        }
        Fixtures.route("/v1/admin/usage") { _ in (403, #"{"detail":"Forbidden"}"#) }
        Fixtures.route("/v1/admin/spend-limit") { _ in (403, #"{"detail":"Forbidden"}"#) }

        await #expect(throws: ProviderError.missingConsoleSession) {
            _ = try await ProviderClient.fetch(account: account(), apiKey: "vibe-key")
        }
    }

    @Test func invalidKeySurfacesHTTPError() async {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { _ in (401, #"{"detail":"Unauthorized"}"#) }

        do {
            _ = try await ProviderClient.fetch(account: account(), apiKey: "bad-key")
            Issue.record("expected an error")
        } catch let error as ProviderError {
            guard case let .http(status, _, _) = error else {
                Issue.record("expected .http, got \(error)")
                return
            }
            #expect(status == 401)
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func missingLoginIsReportedWithoutNetwork() async {
        await #expect(throws: ProviderError.missingLogin) {
            _ = try await ProviderClient.fetchMistralVibe(apiKey: nil, cookieHeader: nil)
        }
    }

    @Test func unrecognizedResponseSurfacesBodySnippet() async {
        Fixtures.activate()
        Fixtures.route("/subscription") { _ in (200, "<html>plain page, no flight data</html>") }
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in
            Fixtures.ok(#"{"error":"something_changed"}"#)
        }

        do {
            _ = try await ProviderClient.fetch(account: account(),
                                               apiKey: nil,
                                               consoleCookies: "ory_session_admin=abc; csrftoken=t")
            Issue.record("expected an error")
        } catch let error as ProviderError {
            guard case let .unexpectedFormat(provider, body) = error else {
                Issue.record("expected .unexpectedFormat, got \(error)")
                return
            }
            #expect(provider == "Mistral (Vibe)")
            #expect(body.contains("something_changed"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    /// Users often paste DevTools' cookie table (name, value, domain, expiry,
    /// size, flags, SameSite) instead of a Cookie request header; both work.
    @Test func devToolsCookieTablePasteIsAccepted() async throws {
        Fixtures.activate()
        let html = try subscriptionHTML()
        Fixtures.route("/subscription") { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            #expect(cookie.contains("ory_session_admin=dummy+value=="))
            #expect(cookie.contains("csrftoken=token-1"))
            // The console's backend 500s without the csrf_token_* cookie,
            // so the full set must be forwarded, not just the session pair.
            #expect(cookie.contains("csrf_token_abc123=dummy-not-used"))
            #expect(!cookie.contains("admin.mistral.ai"))
            return Fixtures.ok(html)
        }

        let tablePaste = [
            "csrf_token_abc123\tdummy-not-used\t.mistral.ai\t/\t2027-06-30, 9:32:57 AM\t119 B\t\u{2713}\t\u{2713}\tLax",
            "csrftoken\ttoken-1\tadmin.mistral.ai\t/\tSession\t41 B\t\u{2713}\t\tStrict",
            "ory_session_admin\t\"dummy+value==\"\t.mistral.ai\t/\t2026-12-24, 4:43:53 PM\t458 B\t\u{2713}\t\u{2713}\tLax",
        ].joined(separator: "\n")

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: tablePaste)
        #expect(snapshot.limit == 150)
    }

    @Test func headerFormatIsStillAccepted() {
        let normalized = ProviderClient.normalizeCookieHeader("ory_session_admin=abc; csrftoken=t; other=x")
        #expect(normalized == "ory_session_admin=abc; csrftoken=t; other=x")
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
