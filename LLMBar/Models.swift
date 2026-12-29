import Foundation

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case openai
    case anthropic
    case mistral
    case mistralVibe = "mistral-vibe"
    case openrouter
    case chatgpt

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .mistral: String(localized: "Mistral (Admin API)")
        case .mistralVibe: "Mistral (Vibe)"
        case .openrouter: "OpenRouter"
        case .chatgpt: "ChatGPT (Codex)"
        }
    }

    var symbolName: String {
        switch self {
        case .openai: "circle.circle"
        case .anthropic: "sparkle"
        case .mistral, .mistralVibe: "wind"
        case .openrouter: "arrow.triangle.branch"
        case .chatgpt: "laptopcomputer"
        }
    }

    /// Whether the provider exposes no budget of its own, so the user must set one.
    var requiresManualBudget: Bool {
        self == .openai || self == .anthropic
    }

    /// Whether the provider authenticates with an API key stored in the
    /// Keychain. ChatGPT and Mistral Vibe reuse local CLI logins instead.
    var requiresAPIKey: Bool {
        self != .chatgpt && self != .mistralVibe
    }

    /// Name of the bundled monochrome SVG resource, if one exists.
    var iconResourceName: String {
        switch self {
        case .openai, .chatgpt: "openai"
        case .anthropic: "claude"
        case .mistral, .mistralVibe: "mistral"
        case .openrouter: "openrouter"
        }
    }

    var helpText: String {
        switch self {
        case .openai:
            String(localized: "Uses the OpenAI Admin API (admin key, starts with sk-admin-) to read month-to-date spend.")
        case .anthropic:
            String(localized: "Uses the Anthropic Admin API (admin key, starts with sk-ant-admin) to read month-to-date spend.")
        case .mistral:
            String(localized: "Uses the Mistral Admin API to read month-to-date spend and the organization spend limit.")
        case .mistralVibe:
            String(localized: "Reads your Vibe plan's monthly usage from Mistral's public billing API with the key stored by the Mistral Vibe CLI (~/.vibe/.env) — no extra setup. The console session below is only a fallback for keys without billing access.")
        case .openrouter:
            String(localized: "Reads the spending cap and remaining credits of your OpenRouter API key.")
        case .chatgpt:
            String(localized: "Reads your ChatGPT plan's Codex usage windows (5-hour and weekly) using the login stored by the Codex CLI. No key needed.")
        }
    }
}

struct Account: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var provider: ProviderKind
    /// Monthly budget in the account currency. Used as the denominator for
    /// providers that do not expose a budget (OpenAI, Anthropic), and as a
    /// fallback for Mistral when no organization spend limit is configured.
    var monthlyBudget: Double?
    var enabled: Bool = true
    /// True when the account was created automatically from a detected
    /// local login rather than manually in Settings.
    var autoDetected: Bool?
}

/// How a usage amount is expressed: money or a percentage of a quota.
enum UsageUnit: Sendable, Equatable {
    case percent
    case currency(String?)
}

/// Fraction of the quota period that has elapsed between periodStart and
/// resetDate — where "on pace" usage sits on the progress bar, and the
/// complement of the prorated remaining share. Nil without period bounds.
func proratedUsedFraction(periodStart: Date?, resetDate: Date?, now: Date = Date()) -> Double? {
    guard let periodStart, let resetDate, resetDate > periodStart else { return nil }
    let elapsed = now.timeIntervalSince(periodStart)
    let total = resetDate.timeIntervalSince(periodStart)
    guard total > 0, elapsed >= 0 else { return nil }
    return min(max(elapsed / total, 0), 1)
}

extension UsageSnapshot {
    var proratedUsedFraction: Double? {
        LLMBar.proratedUsedFraction(periodStart: periodStart, resetDate: resetDate)
    }
}

extension UsageMeter {
    var proratedUsedFraction: Double? {
        LLMBar.proratedUsedFraction(periodStart: periodStart, resetDate: resetDate)
    }
}

extension UsageUnit {
    /// The "used of limit" caption shown under a meter.
    func usedText(used: Double, limit: Double) -> String {
        switch self {
        case .percent:
            return String(localized: "\(Int(used.rounded()))% of the window used")
        case let .currency(code):
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code ?? "USD"
            formatter.locale = Locale(identifier: "en_US")
            // Small amounts keep cents; large ones read cleaner without.
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = min(used.magnitude, limit.magnitude) < 10 ? 2 : 0
            let used = formatter.string(from: NSNumber(value: used)) ?? ""
            let limit = formatter.string(from: NSNumber(value: limit)) ?? ""
            return String(localized: "\(used) of \(limit) used")
        }
    }
}

/// A secondary meter rendered under the main progress bar — e.g. the
/// included API allowance alongside the Vibe Code allowance, or the
/// non-binding ChatGPT quota window.
struct UsageMeter: Sendable, Equatable {
    var used: Double
    var limit: Double
    var unit: UsageUnit
    var label: String
    var resetDate: Date?
    /// Start of the quota period; with resetDate it defines the pace
    /// baseline (expected remaining = time left / period length).
    var periodStart: Date?

    var usedFraction: Double {
        guard limit > 0 else { return 1 }
        return min(max(used / limit, 0), 1)
    }

    var remainingFraction: Double {
        1 - usedFraction
    }

    var remainingPercent: Int {
        Int(((1 - usedFraction) * 100).rounded())
    }
}

/// A usage snapshot reported by a provider client.
struct UsageSnapshot: Sendable {
    var used: Double
    var limit: Double
    var resetDate: Date?
    /// Start of the quota period; with resetDate it defines the pace
    /// baseline (expected remaining = time left / period length).
    var periodStart: Date?
    var unit: UsageUnit = .currency("USD")
    /// Shown next to the provider name, e.g. "5h window" for ChatGPT.
    var label: String?
    /// Extra line of context under the progress bar, e.g. the month pace.
    var detail: String?
    /// Secondary meters rendered under the main bar.
    var meters: [UsageMeter] = []

    var remaining: Double { max(limit - used, 0) }

    var remainingFraction: Double {
        guard limit > 0 else { return 0 }
        return min(max(remaining / limit, 0), 1)
    }

    var remainingPercent: Int {
        Int((remainingFraction * 100).rounded())
    }

    var usedFraction: Double {
        guard limit > 0 else { return 1 }
        return min(max(used / limit, 0), 1)
    }
}

enum AccountState {
    case loading
    case loaded(UsageSnapshot)
    case failed(String)
}

enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    case lowestRemaining
    case averageRemaining

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lowestRemaining: String(localized: "Lowest remaining across accounts")
        case .averageRemaining: String(localized: "Average remaining across accounts")
        }
    }
}

/// How many status bar items the app shows.
enum StatusBarMode: String, Codable, CaseIterable, Identifiable {
    /// One item with a single combined percentage.
    case combined
    /// One item per enabled account, each with its own icon and percentage.
    case perAccount = "per-account"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .combined: String(localized: "Single item (combined %)")
        case .perAccount: String(localized: "One item per account")
        }
    }
}
