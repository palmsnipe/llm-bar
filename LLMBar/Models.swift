import Foundation

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case openai
    case anthropic
    case mistral
    case openrouter

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .mistral: "Mistral"
        case .openrouter: "OpenRouter"
        }
    }

    var symbolName: String {
        switch self {
        case .openai: "circle.circle"
        case .anthropic: "sparkle"
        case .mistral: "wind"
        case .openrouter: "arrow.triangle.branch"
        }
    }

    /// Whether the provider exposes no budget of its own, so the user must set one.
    var requiresManualBudget: Bool {
        self == .openai || self == .anthropic
    }

    var helpText: String {
        switch self {
        case .openai:
            "Uses the OpenAI Admin API (admin key, starts with sk-admin-) to read month-to-date spend."
        case .anthropic:
            "Uses the Anthropic Admin API (admin key, starts with sk-ant-admin) to read month-to-date spend."
        case .mistral:
            "Uses the Mistral Admin API to read month-to-date spend and the organization spend limit."
        case .openrouter:
            "Reads the spending cap and remaining credits of your OpenRouter API key."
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
}

/// A usage snapshot reported by a provider client.
struct UsageSnapshot: Sendable {
    var used: Double
    var limit: Double
    var resetDate: Date?
    var currency: String?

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
        case .lowestRemaining: "Lowest remaining across accounts"
        case .averageRemaining: "Average remaining across accounts"
        }
    }
}
