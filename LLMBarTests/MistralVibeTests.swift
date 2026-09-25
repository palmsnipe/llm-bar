import Foundation
import Testing
@testable import LLMBar

@Suite(.serialized)
struct MistralVibeTests {
    private func account() -> Account {
        Account(name: "Vibe", provider: .mistralVibe, enabled: true)
    }

    /// The console vibe-usage endpoint: a Cookie header carrying the
    /// ory_session + csrftoken cookies, answered with usage_percentage.
    @Test func monthlyPercentageWithConsoleCookies() async throws {
        Fixtures.activate()
        Fixtures.route("/api/billing/v2/vibe-usage") { request in
            #expect(request.url!.host == "console.mistral.ai")
            #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("ory_session_test") == true)
            #expect(request.value(forHTTPHeaderField: "x-csrftoken") == "csrf-token-1")
            return Fixtures.ok("""
            {"usage_percentage":40.0,
             "reset_at":"2026-10-01T00:00:00Z",
             "start_date":"2026-09-01T00:00:00Z",
             "end_date":"2026-10-01T00:00:00Z",
             "payg_enabled":false}
            """)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(),
            apiKey: nil,
            consoleCookies: "ory_session_test=abc; csrftoken=csrf-token-1; other=x")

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
        Fixtures.route("/api/billing/v2/vibe-usage") { _ in
            Fixtures.ok(#"{"usage_percentage":10.0,"reset_at":"2026-10-01T00:00:00.123Z"}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: "ory_session_test=abc")
        #expect(snapshot.used == 10)
        #expect(snapshot.resetDate != nil)
    }

    @Test func cookieWithoutCSRFTokenOmitsHeader() async throws {
        Fixtures.activate()
        Fixtures.route("/api/billing/v2/vibe-usage") { request in
            #expect(request.value(forHTTPHeaderField: "x-csrftoken") == nil)
            return Fixtures.ok(#"{"usage_percentage":0.0}"#)
        }

        let snapshot = try await ProviderClient.fetch(
            account: account(), apiKey: nil, consoleCookies: "ory_session_test=abc")
        #expect(snapshot.used == 0)
        #expect(snapshot.remainingPercent == 100)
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
        Fixtures.route("/api/billing/v2/vibe-usage") { _ in
            Fixtures.ok(#"{"data":{"status":"no_usage_reported"}}"#)
        }

        do {
            _ = try await ProviderClient.fetch(account: account(),
                                               apiKey: nil,
                                               consoleCookies: "ory_session_test=abc")
            Issue.record("expected an error")
        } catch let error as ProviderError {
            guard case let .unexpectedFormat(provider, body) = error else {
                Issue.record("expected .unexpectedFormat, got \(error)")
                return
            }
            #expect(provider == "Mistral (Vibe)")
            #expect(body.contains("no_usage_reported"))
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
