import Foundation
import Testing
@testable import LLMBar

@Suite(.serialized)
struct MistralVibeTests {
    private func account() -> Account {
        Account(name: "Vibe", provider: .mistralVibe, enabled: true)
    }

    private let trPCBody = """
    [{"result":{"data":{"json":{"usage_percentage":40.0,
    "reset_at":"2026-10-01T00:00:00Z","payg_enabled":false}}}}]
    """

    /// The console tRPC endpoint: only csrftoken and ory_session_* cookies
    /// are forwarded, with the X-CSRFToken header derived from csrftoken.
    @Test func monthlyPercentageWithConsoleCookies() async throws {
        Fixtures.activate()
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { request in
            #expect(request.url!.host == "console.mistral.ai")
            #expect(request.value(forHTTPHeaderField: "Accept") == "*/*")
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            #expect(cookie.contains("ory_session_admin=abc"))
            #expect(cookie.contains("csrftoken=csrf-token-1"))
            #expect(!cookie.contains("other=x"))
            #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == "csrf-token-1")
            return Fixtures.ok(trPCBody)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(),
            apiKey: nil,
            consoleCookies: "ory_session_admin=abc; csrftoken=csrf-token-1; other=x")

        #expect(snapshot.used == 40)
        #expect(snapshot.limit == 100)
        #expect(snapshot.remainingPercent == 60)
        #expect(snapshot.unit == .percent)
        #expect(snapshot.label == "monthly plan")
        let expectedReset = ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z")!
        #expect(snapshot.resetDate == expectedReset)
    }

    @Test func resetWithFractionalSecondsIsParsed() async throws {
        Fixtures.activate()
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in
            Fixtures.ok(#"[{"result":{"data":{"json":{"usage_percentage":10.0,"reset_at":"2026-10-01T00:00:00.123Z"}}}}]"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc; csrftoken=t")
        #expect(snapshot.used == 10)
        #expect(snapshot.resetDate != nil)
    }

    @Test func cookiesWithoutSessionOrCSRFAreRejected() async {
        await #expect(throws: ProviderError.incompleteConsoleSession) {
            _ = try await ProviderClient.fetch(
                account: account(), apiKey: nil, consoleCookies: "csrftoken=only")
        }
        await #expect(throws: ProviderError.incompleteConsoleSession) {
            _ = try await ProviderClient.fetch(
                account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc")
        }
    }

    /// Users often paste DevTools' cookie table (name, value, domain, expiry,
    /// size, flags, SameSite) instead of a Cookie request header; both work.
    @Test func devToolsCookieTablePasteIsAccepted() async throws {
        Fixtures.activate()
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            #expect(cookie.contains("ory_session_admin=dummy+value=="))
            #expect(cookie.contains("csrftoken=token-1"))
            #expect(!cookie.contains("admin.mistral.ai"))
            #expect(!cookie.contains("2027-06-30"))
            return Fixtures.ok(trPCBody)
        }

        let tablePaste = [
            "csrf_token_abc123\tdummy-not-used\t.mistral.ai\t/\t2027-06-30, 9:32:57 AM\t119 B\t\u{2713}\t\u{2713}\tLax",
            "csrftoken\ttoken-1\tadmin.mistral.ai\t/\tSession\t41 B\t\u{2713}\t\tStrict",
            "ory_session_admin\t\"dummy+value==\"\t.mistral.ai\t/\t2026-12-24, 4:43:53 PM\t458 B\t\u{2713}\t\u{2713}\tLax",
        ].joined(separator: "\n")

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: tablePaste)
        #expect(snapshot.used == 40)
    }

    @Test func headerFormatIsStillAccepted() {
        let normalized = ProviderClient.normalizeCookieHeader("ory_session_admin=abc; csrftoken=t; other=x")
        #expect(normalized == "ory_session_admin=abc; csrftoken=t; other=x")
    }

    @Test func rejectedSessionSurfacesActionableError() async {
        Fixtures.activate()
        Fixtures.route("/api-ui/trpc/billing.vibeUsage") { _ in (401, #"{"detail":"Unauthorized"}"#) }

        await #expect(throws: ProviderError.consoleSessionRejected) {
            _ = try await ProviderClient.fetch(
                account: account(), apiKey: nil, consoleCookies: "ory_session_admin=abc; csrftoken=old")
        }
    }

    /// Without a console session, a valid API key still validates the
    /// account through whoami, then the provider asks for the session.
    @Test func validKeyWithoutCookiesRequestsConsoleSession() async throws {
        Fixtures.activate()
        Fixtures.route("/api/vibe/whoami") { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer vibe-key")
            return Fixtures.ok(#"{"plan_type":"pro","plan_name":"Pro"}"#)
        }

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
