import Foundation
import ServiceManagement

extension Notification.Name {
    /// Posted synchronously on the main actor whenever the account list,
    /// usage states, or display preferences change.
    static let llmbarModelChanged = Notification.Name("llmbarModelChanged")
}

/// Central model: owns accounts (persisted in UserDefaults), API keys
/// (Keychain), the refresh loop, and the per-account usage states.
@MainActor
@Observable
final class AppModel {
    var accounts: [Account] = [] {
        didSet {
            persistAccounts()
            NotificationCenter.default.post(name: .llmbarModelChanged, object: self)
        }
    }

    var states: [UUID: AccountState] = [:] {
        didSet {
            NotificationCenter.default.post(name: .llmbarModelChanged, object: self)
        }
    }
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false

    /// Published clock so reset countdowns update while the menu is open.

    var refreshIntervalMinutes: Int {
        didSet {
            defaults.set(refreshIntervalMinutes, forKey: Self.intervalKey)
            restartTimer()
            NotificationCenter.default.post(name: .llmbarModelChanged, object: self)
        }
    }

    var displayMode: DisplayMode {
        didSet {
            defaults.set(displayMode.rawValue, forKey: Self.displayModeKey)
            NotificationCenter.default.post(name: .llmbarModelChanged, object: self)
        }
    }

    var statusBarMode: StatusBarMode {
        didSet {
            defaults.set(statusBarMode.rawValue, forKey: Self.statusBarModeKey)
            NotificationCenter.default.post(name: .llmbarModelChanged, object: self)
        }
    }

    var launchAtLogin: Bool {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    private let defaults: UserDefaults
    private let detector: LoginDetector
    private static let accountsKey = "accounts"
    private static let intervalKey = "refreshIntervalMinutes"
    private static let displayModeKey = "displayMode"
    private static let statusBarModeKey = "statusBarMode"
    private static let dismissedKey = "dismissedAutoProviders"
    private static let defaultInterval = 15

    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, detector: LoginDetector = .standard) {
        self.defaults = defaults
        self.detector = detector
        if let data = defaults.data(forKey: Self.accountsKey),
           let saved = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = saved
        }
        let interval = defaults.integer(forKey: Self.intervalKey)
        refreshIntervalMinutes = interval > 0 ? interval : Self.defaultInterval
        let modeRaw = defaults.string(forKey: Self.displayModeKey)
        displayMode = DisplayMode(rawValue: modeRaw ?? "") ?? .lowestRemaining
        let statusModeRaw = defaults.string(forKey: Self.statusBarModeKey)
        statusBarMode = StatusBarMode(rawValue: statusModeRaw ?? "") ?? .combined
        launchAtLogin = SMAppService.mainApp.status == .enabled

        addAutoDetectedAccounts()
        refresh()
        restartTimer()
    }

    /// Creates accounts for local CLI logins found on this machine
    /// (Codex CLI for ChatGPT, Vibe CLI for Mistral). Providers the user
    /// has removed are not re-added.
    private func addAutoDetectedAccounts() {
        let dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
        for candidate in detector.detect() where !dismissed.contains(candidate.provider.rawValue) {
            guard !accounts.contains(where: { $0.provider == candidate.provider }) else { continue }
            accounts.append(candidate)
        }
    }

    // MARK: - Accounts

    func addAccount(_ account: Account, apiKey: String?) {
        if let apiKey, !apiKey.isEmpty {
            KeychainStore.saveKey(apiKey, for: account.id)
        }
        accounts.append(account)
        refresh()
    }

    func updateAccount(_ account: Account, apiKey: String?, consoleCookies: String? = nil) {
        if let apiKey, !apiKey.isEmpty {
            KeychainStore.saveKey(apiKey, for: account.id)
        }
        if let consoleCookies, !consoleCookies.isEmpty {
            KeychainStore.saveConsoleCookies(consoleCookies, for: account.id)
        }
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        refresh()
    }

    func removeAccount(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        states[account.id] = nil
        KeychainStore.deleteKey(for: account.id)
        KeychainStore.deleteConsoleCookies(for: account.id)
        if account.autoDetected == true {
            var dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
            dismissed.insert(account.provider.rawValue)
            defaults.set(Array(dismissed), forKey: Self.dismissedKey)
        }
    }

    func state(for account: Account) -> AccountState {
        states[account.id] ?? .loading
    }

    func apiKey(for account: Account) -> String? {
        KeychainStore.readKey(for: account.id)
    }

    func consoleCookies(for account: Account) -> String? {
        KeychainStore.readConsoleCookies(for: account.id)
    }

    func clearConsoleCookies(for account: Account) {
        KeychainStore.deleteConsoleCookies(for: account.id)
        refresh()
    }

    // MARK: - Refresh

    func refresh() {
        refreshTask?.cancel()
        let enabled = accounts.filter(\.enabled)

        guard !enabled.isEmpty else {
            states = [:]
            lastRefresh = Date()
            return
        }

        isRefreshing = true
        for account in enabled {
            states[account.id] = .loading
        }

        refreshTask = Task { [weak self] in
            let results = await withTaskGroup(of: (UUID, Result<UsageSnapshot, Error>).self) { group in
                for account in enabled {
                    let apiKey = self?.apiKey(for: account) ?? KeychainStore.readKey(for: account.id)
                    let consoleCookies = self?.consoleCookies(for: account)
                        ?? KeychainStore.readConsoleCookies(for: account.id)
                    group.addTask {
                        do {
                            let snapshot = try await ProviderClient.fetch(
                                account: account, apiKey: apiKey, consoleCookies: consoleCookies)
                            return (account.id, .success(snapshot))
                        } catch {
                            return (account.id, .failure(error))
                        }
                    }
                }
                var results: [(UUID, Result<UsageSnapshot, Error>)] = []
                for await result in group {
                    results.append(result)
                }
                return results
            }

            guard !Task.isCancelled else { return }
            self?.apply(results)
        }
    }

    private func apply(_ results: [(UUID, Result<UsageSnapshot, Error>)]) {
        for (id, result) in results {
            switch result {
            case let .success(snapshot):
                states[id] = .loaded(snapshot)
            case let .failure(error):
                states[id] = .failed(error.localizedDescription)
            }
        }
        lastRefresh = Date()
        isRefreshing = false
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(refreshIntervalMinutes * 60),
                                     repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }


    // MARK: - Status bar

    /// The text shown in the macOS status bar.
    var statusBarText: String {
        let snapshots = accounts
            .filter(\.enabled)
            .compactMap { account -> UsageSnapshot? in
                if case let .loaded(snapshot) = states[account.id] {
                    return snapshot
                }
                return nil
            }

        guard !snapshots.isEmpty else {
            return accounts.contains(where: \.enabled) ? "…" : "–"
        }

        let fraction: Double
        switch displayMode {
        case .lowestRemaining:
            fraction = snapshots.map(\.remainingFraction).min() ?? 0
        case .averageRemaining:
            fraction = snapshots.map(\.remainingFraction).reduce(0, +) / Double(snapshots.count)
        }
        return "\(Int((fraction * 100).rounded()))%"
    }

    /// One line of text per metric for a status bar item: the main
    /// percentage first, then one line per secondary meter.
    func statusBarLines(for account: Account) -> [String] {
        guard account.enabled else { return ["–"] }
        if case let .loaded(snapshot) = states[account.id] {
            var lines = ["\(snapshot.remainingPercent)%"]
            for meter in snapshot.meters {
                lines.append("\(meter.remainingPercent)%")
            }
            return lines
        }
        return ["…"]
    }

    /// The single-line form used by tests and compact display.
    func statusBarText(for account: Account) -> String {
        statusBarLines(for: account).joined(separator: "·")
    }

    /// Pace flags aligned with statusBarLines: true when that metric's
    /// remaining share has fallen below the share of the quota period
    /// still remaining — i.e. usage is outpacing the calendar and the
    /// quota will not last until the reset.
    func statusBarPaceFlags(for account: Account) -> [Bool] {
        guard account.enabled,
              case let .loaded(snapshot) = states[account.id]
        else { return [] }
        var flags = [Self.isBehindPace(
            remaining: snapshot.remainingFraction,
            periodStart: snapshot.periodStart,
            reset: snapshot.resetDate
        )]
        for meter in snapshot.meters {
            flags.append(Self.isBehindPace(
                remaining: meter.remainingFraction,
                periodStart: meter.periodStart,
                reset: meter.resetDate
            ))
        }
        return flags
    }

    /// True when the remaining share of the quota is smaller than the
    /// remaining share of the period.
    private static func isBehindPace(remaining: Double, periodStart: Date?, reset: Date?) -> Bool {
        guard let periodStart, let reset, reset > periodStart else { return false }
        let remainingTime = reset.timeIntervalSince(Date())
        guard remainingTime > 0 else { return false }
        let totalTime = reset.timeIntervalSince(periodStart)
        let expectedRemaining = remainingTime / totalTime
        return remaining < expectedRemaining
    }


    /// Hover tooltip for a status bar item, naming each metric.
    func statusBarToolTip(for account: Account) -> String {
        guard account.enabled,
              case let .loaded(snapshot) = states[account.id]
        else { return "" }
        var lines = ["\(snapshot.label ?? account.provider.displayName): "
            + String(localized: "\(snapshot.remainingPercent)% left")]
        for meter in snapshot.meters {
            lines.append("\(meter.label): "
                + String(localized: "\(meter.remainingPercent)% left"))
        }
        return lines.joined(separator: "\n")
    }

    /// Accounts that get their own status bar item in per-account mode.
    var statusBarAccounts: [Account] {
        accounts.filter(\.enabled)
    }

    // MARK: - Persistence

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: Self.accountsKey)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
