import Foundation

enum ProviderError: LocalizedError, Equatable {
    case http(status: Int, provider: String, body: String)
    case missingKey
    case missingBudget
    case missingLogin
    case missingConsoleSession
    case incompleteConsoleSession
    case consoleSessionRejected
    case noUsageData(provider: String)
    case unparsableResponse(provider: String)
    case unexpectedFormat(provider: String, body: String)

    var errorDescription: String? {
        switch self {
        case let .http(status, provider, body):
            let hint: String
            switch status {
            case 401: hint = String(localized: "The API key is missing, invalid, or expired.")
            case 403: hint = String(localized: "The key lacks the required permissions (an admin key is needed for usage endpoints).")
            case 404: hint = String(localized: "The usage endpoint was not found for this account.")
            default: hint = body
            }
            return String(localized: "\(provider): HTTP \(status). \(hint)")
        case .missingKey:
            return String(localized: "No API key set. Add one in Settings.")
        case .missingBudget:
            return String(localized: "No monthly budget set. Add one in Settings.")
        case .missingLogin:
            return String(localized: "No local login found. Install the CLI and sign in (codex login, or vibe setup).")
        case .missingConsoleSession:
            return String(localized: "Mistral (Vibe): usage needs a console session. Sign in at admin.mistral.ai in your browser, copy the Cookie header of any request there, and paste it in Settings.")
        case .incompleteConsoleSession:
            return String(localized: "Mistral (Vibe): the pasted cookies must include an ory_session_* cookie. Copy all cookies shown for admin.mistral.ai in DevTools and paste them in Settings.")
        case .consoleSessionRejected:
            return String(localized: "Mistral (Vibe): the console rejected this session. Sign in again at admin.mistral.ai and paste a fresh Cookie header in Settings.")
        case let .noUsageData(provider):
            return String(localized: "\(provider): no usage windows reported (is the plan active?).")
        case let .unparsableResponse(provider):
            return String(localized: "\(provider): unexpected response format.")
        case let .unexpectedFormat(provider, body):
            return String(localized: "\(provider): unrecognized usage format — \(body)")
        }
    }
}

/// One client per provider. All calls are plain HTTPS GETs with an API key;
/// responses are decoded with tolerant, minimal schemas. The session is a
/// var so tests can substitute a stubbed URLSession.
enum ProviderClient {
    /// Swappable so tests can substitute a stubbed URLSession.
    nonisolated(unsafe) static var urlSession = URLSession(configuration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return configuration
    }())

    private static func get(_ url: URL, headers: [String: String], provider: String) async throws -> Data {
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.unparsableResponse(provider: provider)
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data.prefix(200), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ProviderError.http(status: http.statusCode, provider: provider, body: body)
        }
        return data
    }

    static func fetch(account: Account, apiKey: String?, consoleCookies: String? = nil) async throws -> UsageSnapshot {
        switch account.provider {
        case .openai: return try await fetchOpenAI(apiKey: apiKey, budget: account.monthlyBudget)
        case .anthropic: return try await fetchAnthropic(apiKey: apiKey, budget: account.monthlyBudget)
        case .mistral: return try await fetchMistral(apiKey: apiKey, budget: account.monthlyBudget)
        case .mistralVibe:
            return try await fetchMistralVibe(apiKey: apiKey ?? mistralVibeAPIKey(),
                                             cookieHeader: consoleCookies)
        case .openrouter: return try await fetchOpenRouter(apiKey: apiKey)
        case .chatgpt: return try await fetchChatGPT()
        }
    }

    // MARK: - OpenAI

    private struct OpenAICosts: Decodable {
        struct Bucket: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable {
                    let value: Double?
                    let currency: String?
                }
                let amount: Amount?
            }
            let results: [Result]
        }
        let data: [Bucket]
    }

    /// Month-to-date spend from the Admin Costs API, against a user-set budget.
    static func fetchOpenAI(apiKey: String?, budget: Double?) async throws -> UsageSnapshot {
        guard let apiKey, !apiKey.isEmpty else { throw ProviderError.missingKey }
        guard let budget, budget > 0 else { throw ProviderError.missingBudget }

        let (start, now) = monthToDateRange()
        var components = URLComponents(url: URL(string: "https://api.openai.com/v1/organization/costs")!,
                                        resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "start_time", value: String(Int(start.timeIntervalSince1970))),
            URLQueryItem(name: "end_time", value: String(Int(now.timeIntervalSince1970 + 60))),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "31"),
        ]

        let data = try await get(components.url!,
                                 headers: ["Authorization": "Bearer \(apiKey)"],
                                 provider: "OpenAI")
        let decoded = try JSONDecoder().decode(OpenAICosts.self, from: data)
        let spend = decoded.data.reduce(0.0) { sum, bucket in
            sum + bucket.results.reduce(0.0) { $0 + ($1.amount?.value ?? 0) }
        }
        let currency = decoded.data.first?.results.first?.amount?.currency ?? "USD"

        return UsageSnapshot(
            used: spend,
            limit: budget,
            resetDate: nextMonthStart(),
            periodStart: start,
            unit: .currency(currency),
            detail: monthPaceDetail(spend: spend, code: currency)
        )
    }

    // MARK: - Anthropic

    private struct AnthropicCostReport: Decodable {
        struct Item: Decodable {
            let spend: Double?
        }
        let hasMore: Bool?
        let data: [Item]
    }

    static func fetchAnthropic(apiKey: String?, budget: Double?) async throws -> UsageSnapshot {
        guard let apiKey, !apiKey.isEmpty else { throw ProviderError.missingKey }
        guard let budget, budget > 0 else { throw ProviderError.missingBudget }

        let (start, now) = monthToDateRange()
        let formatter = ISO8601DateFormatter()
        var components = URLComponents(url: URL(string: "https://api.anthropic.com/v1/organizations/cost_report")!,
                                        resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "starting_at", value: formatter.string(from: start)),
            URLQueryItem(name: "ending_at", value: formatter.string(from: now)),
            URLQueryItem(name: "limit", value: "100"),
        ]

        let data = try await get(components.url!,
                                 headers: [
                                     "x-api-key": apiKey,
                                     "anthropic-version": "2023-06-01",
                                 ],
                                 provider: "Anthropic")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(AnthropicCostReport.self, from: data)
        let spend = decoded.data.reduce(0.0) { $0 + ($1.spend ?? 0) }

        return UsageSnapshot(
            used: spend,
            limit: budget,
            resetDate: nextMonthStart(),
            periodStart: start,
            unit: .currency("USD"),
            detail: monthPaceDetail(spend: spend, code: "USD")
        )
    }

    // MARK: - Mistral

    /// Admin API keys authenticate with x-api-key; regular keys (like the
    /// Vibe CLI's) use Bearer. Both are sent so either kind works.
    private static func adminHeaders(_ apiKey: String) -> [String: String] {
        ["x-api-key": apiKey, "Authorization": "Bearer \(apiKey)"]
    }

    /// The Mistral Admin API is a preview, enterprise-tier API without a
    /// published JSON schema for /admin/usage, so the money amounts are
    /// located structurally: every dictionary that carries a numeric
    /// "amount" contributes it once, and a "currency" string is picked up
    /// along the way.
    static func fetchMistral(apiKey: String?, budget: Double?) async throws -> UsageSnapshot {
        guard let apiKey, !apiKey.isEmpty else { throw ProviderError.missingKey }

        let calendar = Calendar.current
        let now = Date()
        let month = calendar.component(.month, from: now)
        let year = calendar.component(.year, from: now)

        var components = URLComponents(url: URL(string: "https://api.mistral.ai/v1/admin/usage")!,
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "month", value: String(month)),
            URLQueryItem(name: "year", value: String(year)),
        ]
        let usageData = try await get(components.url!,
                                      headers: adminHeaders(apiKey),
                                      provider: "Mistral")
        guard let usageJSON = try? JSONSerialization.jsonObject(with: usageData) as? [String: Any] else {
            throw ProviderError.unparsableResponse(provider: "Mistral")
        }
        let (spend, currency) = extractMoney(from: usageJSON)

        var limit = budget ?? 0
        if let limitData = try? await get(URL(string: "https://api.mistral.ai/v1/admin/spend-limit")!,
                                         headers: adminHeaders(apiKey),
                                         provider: "Mistral"),
           let limitJSON = try? JSONSerialization.jsonObject(with: limitData) as? [String: Any],
           let organizationLimit = extractLimit(from: limitJSON) {
            limit = organizationLimit
        }

        guard limit > 0 else { throw ProviderError.missingBudget }

        return UsageSnapshot(
            used: spend,
            limit: limit,
            resetDate: nextMonthStart(),
            periodStart: monthToDateRange().start,
            unit: .currency(currency ?? "EUR")
        )
    }

    private static func extractMoney(from node: Any) -> (Double, String?) {
        var sum = 0.0
        var currency: String?

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let amount = dict["amount"] as? Double {
                    sum += amount
                } else if let amount = dict["amount"] as? Int {
                    sum += Double(amount)
                } else if let amount = dict["cost"] as? Double {
                    sum += amount
                } else {
                    for value in dict.values { walk(value) }
                }
                if currency == nil, let code = dict["currency"] as? String {
                    currency = code
                }
            } else if let array = node as? [Any] {
                for element in array { walk(element) }
            }
        }

        walk(node)
        return (sum, currency)
    }

    private static func extractLimit(from node: [String: Any]) -> Double? {
        if let amount = node["amount"] as? Double { return amount }
        if let amount = node["amount"] as? Int { return Double(amount) }
        if let amount = node["limit"] as? Double { return amount }
        if let amount = node["limit"] as? Int { return Double(amount) }
        return nil
    }

    // MARK: - OpenRouter

    private struct OpenRouterKeyResponse: Decodable {
        struct KeyInfo: Decodable {
            let label: String?
            let limit: Double?
            let limitReset: String?
            let limitRemaining: Double?
            let usageDaily: Double?
            let isFreeTier: Bool?
        }
        let data: KeyInfo
    }

    private struct OpenRouterCreditsResponse: Decodable {
        struct Credits: Decodable {
            let totalCredits: Double?
            let totalUsage: Double?
        }
        let data: Credits
    }

    static func fetchOpenRouter(apiKey: String?) async throws -> UsageSnapshot {
        guard let apiKey, !apiKey.isEmpty else { throw ProviderError.missingKey }

        let keyData = try await get(URL(string: "https://openrouter.ai/api/v1/key")!,
                                    headers: ["Authorization": "Bearer \(apiKey)"],
                                    provider: "OpenRouter")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let keyInfo = try decoder.decode(OpenRouterKeyResponse.self, from: keyData).data

        // A key with a spending cap reports its own limit and reset.
        if let limit = keyInfo.limit, limit > 0 {
            let remaining = keyInfo.limitRemaining ?? limit
            let (reset, periodStart) = openRouterWindow(from: keyInfo.limitReset)
            return UsageSnapshot(
                used: max(limit - remaining, 0),
                limit: limit,
                resetDate: reset,
                periodStart: periodStart,
                unit: .currency("USD"),
                detail: keyInfo.usageDaily.map { String(localized: "Today: \(moneyString($0, code: "USD"))") }
            )
        }

        // Without a per-key cap, fall back to the prepaid credit balance.
        let creditsData = try await get(URL(string: "https://openrouter.ai/api/v1/credits")!,
                                        headers: ["Authorization": "Bearer \(apiKey)"],
                                        provider: "OpenRouter")
        let credits = try decoder.decode(OpenRouterCreditsResponse.self, from: creditsData).data
        guard let totalCredits = credits.totalCredits, totalCredits > 0 else {
            throw ProviderError.unparsableResponse(provider: "OpenRouter")
        }
        return UsageSnapshot(
            used: credits.totalUsage ?? 0,
            limit: totalCredits,
            resetDate: nil,
            unit: .currency("USD")
        )
    }

    /// limit_reset is a reset type, not a date: "daily", "weekly",
    /// "monthly", or null when the cap never resets.
    private static func openRouterWindow(from resetType: String?) -> (reset: Date?, periodStart: Date?) {
        let calendar = Calendar.current
        let now = Date()
        switch resetType?.lowercased() {
        case "daily":
            let reset = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0),
                                          matchingPolicy: .nextTime)
            return (reset, reset.map { $0.addingTimeInterval(-86_400) })
        case "weekly":
            let reset = calendar.date(byAdding: .day, value: 7, to: now)
            return (reset, now)
        case "monthly":
            return (nextMonthStart(), monthToDateRange().start)
        default:
            return (nil, nil)
        }
    }

    // MARK: - Mistral Vibe (subscription)

    /// Public billing API the Vibe CLI itself reads for its plan footer
    /// (vibe/app_server/_billing.py): /v1/billing/subscription names the
    /// plan, /v1/billing/budget reports the monthly Vibe Code allowance and
    /// the included API allowance, with their windows. It authenticates with
    /// the plain CLI key — no browser session needed.
    private static let billingBudgetURL = URL(string: "https://api.mistral.ai/v1/billing/budget")!
    private static let billingSubscriptionURL = URL(string: "https://api.mistral.ai/v1/billing/subscription")!

    private struct BillingBudgetResponse: Decodable {
        let vibeBudget: BillingBudget?
        let apiBudget: BillingBudget?
    }

    private struct BillingBudget: Decodable {
        let usagePercentage: Double?
        let initialBudget: Double?
        let included: Bool?
        let currency: String?
        let resetAt: String?
        let windows: [BillingWindow]?

        /// Whether the plan includes this allowance. Vibe reads `included`,
        /// falling back to a positive `initial_budget` on older backends.
        var hasAllowance: Bool {
            if let included { return included }
            return (initialBudget ?? 0) > 0
        }

        var monthWindow: BillingWindow? {
            windows?.first { $0.name == "month" }
        }
    }

    private struct BillingWindow: Decodable {
        let name: String?
        let usagePercentage: Double?
        let amount: Double?
        let used: Double?
        let resetsAt: String?
    }

    private struct BillingSubscription: Decodable {
        let planName: String?
    }

    /// Reads the plan allowances from the public billing API. Returns nil
    /// when the response carries no Vibe Code allowance (a platform that
    /// does not serve billing, or a plan without one), so the caller can
    /// fall back to the console session.
    static func fetchMistralVibeBilling(apiKey: String) async throws -> UsageSnapshot? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let data = try await get(billingBudgetURL,
                                 headers: ["Authorization": "Bearer \(apiKey)"],
                                 provider: "Mistral (Vibe)")
        guard let response = try? decoder.decode(BillingBudgetResponse.self, from: data),
              let vibe = response.vibeBudget,
              vibe.hasAllowance
        else { return nil }

        // The month window carries exact amounts; the top-level fields are
        // the fallback for backends that predate windows.
        let window = vibe.monthWindow
        let limit = window?.amount ?? vibe.initialBudget ?? 0
        let used = window?.used ?? vibe.usagePercentage.map { limit * $0 / 100 } ?? 0
        guard limit > 0, used.isFinite else { return nil }

        let resetDate = (window?.resetsAt ?? vibe.resetAt).flatMap(iso8601Date)
        let periodStart = monthToDateRange().start
        let currency = vibe.currency ?? "USD"

        // The plan name labels the row; a failure here is not worth failing the read.
        var label = String(localized: "monthly plan")
        if let subscriptionData = try? await get(billingSubscriptionURL,
                                                 headers: ["Authorization": "Bearer \(apiKey)"],
                                                 provider: "Mistral (Vibe)"),
           let subscription = try? decoder.decode(BillingSubscription.self, from: subscriptionData),
           let planName = subscription.planName, !planName.isEmpty {
            label = planName
        }

        var meters: [UsageMeter] = []
        if let api = response.apiBudget, api.hasAllowance {
            let apiWindow = api.monthWindow
            let apiLimit = apiWindow?.amount ?? api.initialBudget ?? 0
            let apiUsed = apiWindow?.used ?? api.usagePercentage.map { apiLimit * $0 / 100 } ?? 0
            if apiLimit > 0 {
                meters.append(UsageMeter(
                    used: apiUsed,
                    limit: apiLimit,
                    unit: .currency(api.currency ?? currency),
                    label: String(localized: "Included API"),
                    resetDate: (apiWindow?.resetsAt ?? api.resetAt).flatMap(iso8601Date),
                    periodStart: periodStart
                ))
            }
        }
        // Windows beyond the month (a week, say) stack as extra meters.
        for extra in vibe.windows ?? [] where extra.name != "month" {
            let extraLimit = extra.amount ?? 0
            let extraUsed = extra.used ?? extra.usagePercentage.map { extraLimit * $0 / 100 } ?? 0
            guard extraLimit > 0 else { continue }
            meters.append(UsageMeter(
                used: extraUsed,
                limit: extraLimit,
                unit: .currency(currency),
                label: String(localized: "\(extra.name ?? "") window"),
                resetDate: extra.resetsAt.flatMap(iso8601Date),
                periodStart: nil
            ))
        }

        return UsageSnapshot(
            used: used,
            limit: limit,
            resetDate: resetDate,
            periodStart: periodStart,
            unit: .currency(currency),
            label: label,
            meters: meters
        )
    }

    /// tRPC batch endpoint the console's usage page calls (matches CodexBar's
    /// current implementation; the old /api/billing/v2/vibe-usage is gone).
    private static let vibeUsageURL = URL(string: "https://console.mistral.ai/api-ui/trpc/billing.vibeUsage?batch=1&input=%7B%220%22%3A%7B%22json%22%3Anull%2C%22meta%22%3A%7B%22values%22%3A%5B%22undefined%22%5D%2C%22v%22%3A1%7D%7D%7D")!

    private struct VibeTRPCResponse: Decodable {
        let result: ResultPayload
        struct ResultPayload: Decodable {
            let data: DataPayload
            struct DataPayload: Decodable {
                let json: VibeJSON
                struct VibeJSON: Decodable {
                    let usagePercentage: Double
                    let resetAt: String?
                    enum CodingKeys: String, CodingKey {
                        case usagePercentage = "usage_percentage"
                        case resetAt = "reset_at"
                    }
                }
            }
        }
    }

    /// The Mistral Vibe CLI stores its API key in $VIBE_HOME/.env as
    /// MISTRAL_API_KEY=.... The public billing API reads the plan's
    /// allowances with that key alone; the console session (subscription
    /// page, then the tRPC percentage) is the fallback for keys without
    /// billing access, and the Admin API the last resort. All pasted
    /// cookies are forwarded, exactly as the console itself does — its
    /// backend rejects requests missing the csrf_token_* server-side cookie.
    static func fetchMistralVibe(apiKey: String?, cookieHeader: String?) async throws -> UsageSnapshot {
        let pasted = normalizeCookieHeader(cookieHeader ?? "")

        // The public billing API needs only the CLI key — try it before the
        // browser-session scraping, which breaks whenever the console changes.
        if let apiKey, !apiKey.isEmpty,
           let snapshot = try? await fetchMistralVibeBilling(apiKey: apiKey) {
            return snapshot
        }

        if !pasted.isEmpty {
            guard firstCookiePair(startingWith: "ory_session_", in: pasted) != nil
            else {
                throw ProviderError.incompleteConsoleSession
            }
            // csrftoken is session-scoped and often absent from a DevTools
            // copy; the tRPC GET works without it, so only send X-CSRFToken
            // when it is present. The console validates its whole cookie
            // set (including the csrf_token_* server-side cookie), so
            // forward everything the browser sends.
            let cookie = pasted
            let csrf = cookieValue(named: "csrftoken", in: pasted)

            // The subscription page carries the included monthly allowances
            // with amounts and an exact reset date — the richest source.
            do {
                let data = try await get(
                    URL(string: "https://admin.mistral.ai/subscription")!,
                    headers: ["Cookie": cookie, "Accept": "text/html"],
                    provider: "Mistral (Vibe)")
                if let html = String(data: data, encoding: .utf8),
                   let budgets = parseSubscriptionBudgets(html: html),
                   let vibe = budgets.vibe {
                    return UsageSnapshot(
                        used: vibe.usedAmount,
                        limit: vibe.initialBudget,
                        resetDate: vibe.resetAt ?? nextMonthStart(),
                        periodStart: monthToDateRange().start,
                        unit: .currency(vibe.currency),
                        label: String(localized: "monthly plan"),
                        meters: budgets.api.map { api in
                            [UsageMeter(
                                used: api.usedAmount,
                                limit: api.initialBudget,
                                unit: .currency(api.currency),
                                label: String(localized: "Included API"),
                                resetDate: api.resetAt,
                                periodStart: monthToDateRange().start
                            )]
                        } ?? []
                    )
                }
            } catch let ProviderError.http(status, _, _) where status == 401 || status == 403 {
                throw ProviderError.consoleSessionRejected
            } catch {
                // Fall through to the percentage endpoint.
            }

            // Otherwise the console's tRPC endpoint reports the bare
            // monthly usage percentage.
            let data: Data
            do {
                var trpcHeaders = ["Accept": "*/*", "Cookie": cookie]
                if let csrf { trpcHeaders["X-CSRFToken"] = csrf }
                data = try await get(vibeUsageURL,
                                     headers: trpcHeaders,
                                     provider: "Mistral (Vibe)")
            } catch let ProviderError.http(status, _, _) where status == 401 || status == 403 {
                throw ProviderError.consoleSessionRejected
            }

            if let snapshot = vibeUsageSnapshot(from: data) {
                return snapshot
            }
            throw ProviderError.unexpectedFormat(provider: "Mistral (Vibe)",
                                                 body: bodySnippet(data))
        }

        // Without a console session, a key with Mistral Admin API access
        // still reports month-to-date spend and the organization spend
        // limit — no browser session needed at all.
        guard let apiKey, !apiKey.isEmpty else { throw ProviderError.missingLogin }
        _ = try await get(URL(string: "https://console.mistral.ai/api/vibe/whoami")!,
                          headers: ["Authorization": "Bearer \(apiKey)"],
                          provider: "Mistral (Vibe)")
        if var snapshot = try? await fetchMistral(apiKey: apiKey, budget: nil),
           snapshot.limit > 0 {
            snapshot.label = String(localized: "monthly plan")
            return snapshot
        }
        throw ProviderError.missingConsoleSession
    }

    private static func vibeUsageSnapshot(from data: Data) -> UsageSnapshot? {
        guard let batch = try? JSONDecoder().decode([VibeTRPCResponse].self, from: data),
              let json = batch.first?.result.data.json,
              json.usagePercentage.isFinite,
              (0...100).contains(json.usagePercentage)
        else {
            return nil
        }

        return UsageSnapshot(
            used: json.usagePercentage,
            limit: 100,
            resetDate: json.resetAt.flatMap(iso8601Date),
            periodStart: monthToDateRange().start,
            unit: .percent,
            label: String(localized: "monthly plan")
        )
    }

    private static func iso8601Date(_ string: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: string) {
            return date
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string)
    }

    /// Normalizes whatever the user could copy: either a `Cookie:` request
    /// header ("a=1; b=2") or DevTools' cookie-table rows
    /// ("name<TAB>value<TAB>domain<TAB>…").
    static func normalizeCookieHeader(_ pasted: String) -> String {
        var pairs: [String] = []

        for line in pasted.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            if fields.count >= 2 {
                let name = fields[0].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let value = fields[1].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !name.isEmpty, !value.isEmpty, !name.contains(" ") {
                    pairs.append("\(name)=\(value)")
                    continue
                }
            }
            pairs.append(contentsOf: line.split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) })
        }

        return pairs
            .filter { $0.contains("=") && !$0.hasPrefix("=") }
            .joined(separator: "; ")
    }

    private static func cookieValue(named name: String, in cookieHeader: String) -> String? {
        for pair in cookieHeader.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == name
            else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func firstCookiePair(startingWith prefix: String, in cookieHeader: String) -> String? {
        for pair in cookieHeader.split(separator: ";") {
            let trimmed = pair.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(prefix), trimmed.contains("=") {
                return trimmed
            }
        }
        return nil
    }

    /// Reads MISTRAL_API_KEY from the Vibe CLI's dotenv file.
    static func mistralVibeAPIKey(vibeHome: URL? = nil) -> String? {
        let home = vibeHome ?? defaultVibeHome()
        guard let contents = try? String(contentsOf: home.appendingPathComponent(".env"),
                                         encoding: .utf8)
        else { return nil }

        for line in contents.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == "MISTRAL_API_KEY"
            else { continue }
            let key = parts[1]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return key.isEmpty ? nil : key
        }
        return nil
    }

    private static func defaultVibeHome() -> URL {
        if let home = ProcessInfo.processInfo.environment["VIBE_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home)
        }
        return FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe")
    }

    private static func bodySnippet(_ data: Data) -> String {
        String(data: data.prefix(200), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "empty response"
    }

    // MARK: - ChatGPT (Codex subscription)

    private struct ChatGPTUsageResponse: Decodable {
        struct Window: Decodable {
            let usedPercent: Double?
            let resetAt: Double?
            let resetAfterSeconds: Double?
            let limitWindowSeconds: Double?
        }
        struct RateLimit: Decodable {
            let primaryWindow: Window?
            let secondaryWindow: Window?
        }
        let rateLimit: RateLimit?
    }

    struct CodexCredentials {
        let accessToken: String
        let accountID: String?
    }

    /// ChatGPT Pro/Plus subscription usage is not exposed by any official
    /// API. Like CodexBar, this provider reuses the local Codex CLI login
    /// (~/.codex/auth.json) and reads the account's usage windows from the
    /// ChatGPT backend. The binding constraint (5h or weekly, whichever is
    /// closer to its limit) becomes the account snapshot.
    static func fetchChatGPT(authFileURL: URL? = nil) async throws -> UsageSnapshot {
        let credentials = try codexCredentials(authFileURL: authFileURL)

        var headers = ["Authorization": "Bearer \(credentials.accessToken)"]
        if let accountID = credentials.accountID {
            headers["chatgpt-account-id"] = accountID
        }
        let data = try await get(URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
                                 headers: headers,
                                 provider: "ChatGPT (Codex)")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(ChatGPTUsageResponse.self, from: data)

        let windows: [(UsageSnapshot, String)] = [
            windowSnapshot(decoded.rateLimit?.primaryWindow),
            windowSnapshot(decoded.rateLimit?.secondaryWindow),
        ].compactMap { $0 }

        guard !windows.isEmpty else {
            throw ProviderError.noUsageData(provider: "ChatGPT (Codex)")
        }

        let binding = windows.min { $0.0.remainingFraction < $1.0.remainingFraction }!
        var snapshot = binding.0
        if let other = windows.first(where: { $0.1 != binding.1 }) {
            snapshot.meters = [UsageMeter(
                used: other.0.used,
                limit: other.0.limit,
                unit: other.0.unit,
                label: other.1,
                resetDate: other.0.resetDate,
                periodStart: other.0.periodStart
            )]
        }
        return snapshot
    }

    private static func windowSnapshot(_ window: ChatGPTUsageResponse.Window?)
        -> (UsageSnapshot, String)?
    {
        guard let window, let usedPercent = window.usedPercent else { return nil }
        let used = min(max(usedPercent, 0), 100)
        let resetDate: Date?
        if let resetAt = window.resetAt {
            resetDate = Date(timeIntervalSince1970: resetAt)
        } else if let resetAfter = window.resetAfterSeconds {
            resetDate = Date().addingTimeInterval(resetAfter)
        } else {
            resetDate = nil
        }
        // The backend only names window slots (primary/secondary), not
        // durations; the label comes from limit_window_seconds, since a
        // weekly quota can sit in either slot depending on the plan.
        let label = windowLabel(window.limitWindowSeconds)
        // Rolling window: the period spans from the reset back by the
        // window duration.
        let periodStart = resetDate.flatMap { reset in
            window.limitWindowSeconds.map { reset.addingTimeInterval(-$0) }
        }
        return (
            UsageSnapshot(
                used: used,
                limit: 100,
                resetDate: resetDate,
                periodStart: periodStart,
                unit: .percent,
                label: label
            ),
            label
        )
    }

    private static func windowLabel(_ seconds: Double?) -> String {
        switch seconds {
        case 604_800: return String(localized: "weekly window")
        case 18_000: return String(localized: "5h window")
        default: break
        }
        guard let seconds, seconds > 0 else { return String(localized: "usage window") }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        let text = formatter.string(from: seconds) ?? "usage"
        return String(localized: "\(text) window")
    }

    /// Loads the OAuth token written by `codex login`.
    static func codexCredentials(authFileURL: URL? = nil) throws -> CodexCredentials {
        let url = authFileURL ?? defaultCodexAuthURL()
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String,
              !accessToken.isEmpty
        else {
            throw ProviderError.missingLogin
        }
        let accountID = (tokens["account_id"] as? String)
            ?? (json["chatgpt_account_id"] as? String)
        return CodexCredentials(accessToken: accessToken, accountID: accountID)
    }

    static func defaultCodexAuthURL() -> URL {
        if let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !codexHome.isEmpty {
            return URL(fileURLWithPath: codexHome).appendingPathComponent("auth.json")
        }
        return FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
    }

    // MARK: - Mistral subscription allowances

    struct MistralBudget {
        var usagePercentage: Double
        var initialBudget: Double
        var currency: String
        var resetAt: Date?

        var usedAmount: Double {
            initialBudget * usagePercentage / 100
        }
    }

    struct MistralSubscriptionBudgets {
        var api: MistralBudget?
        var vibe: MistralBudget?
    }

    private struct RawBudget: Decodable {
        let usagePercentage: Double
        let initialBudget: Double
        let currency: String
        let resetAt: String?

        enum CodingKeys: String, CodingKey {
            case usagePercentage = "usage_percentage"
            case initialBudget = "initial_budget"
            case currency
            case resetAt = "reset_at"
        }
    }

    private static let flightPushMarker = Data("self.__next_f.push(".utf8)

    /// The subscription page embeds the plan's included allowances (API and
    /// Vibe Code) as a budget object inside Next.js flight data. The chunks
    /// are JSON-encoded push arguments, so they are decoded before scanning.
    static func parseSubscriptionBudgets(html: String) -> MistralSubscriptionBudgets? {
        let payload = Data(joinedFlightPayload(html).utf8)
        guard !payload.isEmpty else { return nil }

        var api: MistralBudget?
        var vibe: MistralBudget?
        var cursor = payload.startIndex
        let budgetMarker = Data("\"budget\":".utf8)

        while cursor < payload.endIndex,
              let markerRange = payload.range(of: budgetMarker, in: cursor..<payload.endIndex) {
            var start = markerRange.upperBound
            while start < payload.endIndex, isWhitespace(payload[start]) {
                start = payload.index(after: start)
            }
            if start < payload.endIndex, payload[start] == UInt8(ascii: "{"),
               let end = jsonContainerEnd(in: payload, from: start),
               let object = try? JSONSerialization.jsonObject(
                   with: payload.subdata(in: start..<end)) as? [String: Any] {
                api = api ?? budget(from: object["api_budget"])
                vibe = vibe ?? budget(from: object["vibe_budget"])
            }
            cursor = markerRange.upperBound
        }

        guard api != nil || vibe != nil else { return nil }
        return MistralSubscriptionBudgets(api: api, vibe: vibe)
    }

    private static func budget(from value: Any?) -> MistralBudget? {
        guard let dictionary = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dictionary),
              let raw = try? JSONDecoder().decode(RawBudget.self, from: data)
        else { return nil }
        guard raw.initialBudget > 0, raw.usagePercentage >= 0,
              (raw.initialBudget * raw.usagePercentage / 100).isFinite
        else { return nil }
        return MistralBudget(
            usagePercentage: raw.usagePercentage,
            initialBudget: raw.initialBudget,
            currency: raw.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            resetAt: raw.resetAt.flatMap(iso8601Date)
        )
    }

    private static func joinedFlightPayload(_ html: String) -> String {
        let data = Data(html.utf8)
        var chunks: [String] = []
        var cursor = data.startIndex

        while cursor < data.endIndex,
              let markerRange = data.range(of: flightPushMarker, in: cursor..<data.endIndex) {
            var start = markerRange.upperBound
            while start < data.endIndex, isWhitespace(data[start]) {
                start = data.index(after: start)
            }
            guard start < data.endIndex, data[start] == UInt8(ascii: "[") else {
                cursor = markerRange.upperBound
                continue
            }
            guard let end = jsonContainerEnd(in: data, from: start),
                  let array = try? JSONSerialization.jsonObject(
                      with: data.subdata(in: start..<end)) as? [Any],
                  array.count >= 2,
                  (array[0] as? Int) == 1,
                  let chunk = array[1] as? String
            else {
                cursor = start < data.endIndex ? data.index(after: start) : start
                continue
            }
            chunks.append(chunk)
            cursor = end
        }
        return chunks.joined()
    }

    private static func jsonContainerEnd(in data: Data, from start: Data.Index) -> Data.Index? {
        var expectedClosers: [UInt8] = []
        var inString = false
        var escaped = false
        var index = start
        while index < data.endIndex {
            let byte = data[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else {
                switch byte {
                case UInt8(ascii: "\""):
                    inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    expectedClosers.append(byte == UInt8(ascii: "[")
                        ? UInt8(ascii: "]") : UInt8(ascii: "}"))
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    guard expectedClosers.last == byte else { return nil }
                    expectedClosers.removeLast()
                    if expectedClosers.isEmpty { return data.index(after: index) }
                default:
                    break
                }
            }
            index = data.index(after: index)
        }
        return nil
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 9 || byte == 10 || byte == 13 || byte == 32
    }

    // MARK: - Shared date helpers

    private static func moneyString(_ value: Double, code: String?) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code ?? "USD"
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    /// Average spend per day so far this month, for budget-based providers.
    private static func monthPaceDetail(spend: Double, code: String?) -> String? {
        guard spend > 0 else { return nil }
        let dayOfMonth = Calendar.current.component(.day, from: Date())
        let perDay = spend / Double(max(dayOfMonth, 1))
        return String(localized: "Pace: ~\(moneyString(perDay, code: code)) per day")
    }

    private static func monthToDateRange() -> (start: Date, now: Date) {
        let calendar = Calendar.current
        let now = Date()
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
        return (start, now)
    }

    private static func nextMonthStart() -> Date {
        let calendar = Calendar.current
        let now = Date()
        let next = calendar.date(byAdding: .month, value: 1, to: now)!
        return calendar.date(from: calendar.dateComponents([.year, .month], from: next))!
    }
}
