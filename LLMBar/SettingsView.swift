import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var editorTarget: Account?
    @State private var editorIsNew = false

    var body: some View {
        @Bindable var model = model

        Form {
            Section("General") {
                Picker("Status bar items", selection: $model.statusBarMode) {
                    ForEach(StatusBarMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if model.statusBarMode == .combined {
                    Picker("Status bar shows", selection: $model.displayMode) {
                        ForEach(DisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }
                Picker("Refresh every", selection: $model.refreshIntervalMinutes) {
                    ForEach([5, 10, 15, 30, 60], id: \.self) { minutes in
                        Text("\(minutes) min").tag(minutes)
                    }
                }
                Toggle("Launch at login", isOn: $model.launchAtLogin)
            }

            Section {
                ForEach(model.accounts) { account in
                    AccountRow(account: account) {
                        editorTarget = account
                        editorIsNew = false
                    }
                }
                Button {
                    editorTarget = Account(name: "", provider: .openai)
                    editorIsNew = true
                } label: {
                    Label("Add Account…", systemImage: "plus")
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Click an account to edit it. ChatGPT and Mistral (Vibe) accounts are created automatically when their CLI logins exist. API keys are stored in the macOS Keychain.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 460)
        .sheet(item: $editorTarget) { account in
            AccountEditor(account: account, isNew: editorIsNew)
        }
    }

    private struct AccountRow: View {
        let account: Account
        let onEdit: () -> Void
        @Environment(AppModel.self) private var model

        var body: some View {
            HStack {
                providerIcon
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text(account.name.isEmpty ? "Untitled" : account.name)
                    Text(rowSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { account.enabled },
                    set: { newValue in
                        model.updateAccount(account.withEnabled(newValue), apiKey: nil)
                    }
                ))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .contentShape(Rectangle())
            .onTapGesture { onEdit() }
        }

        @ViewBuilder
        private var providerIcon: some View {
            if let icon = BrandIcons.image(for: account.provider) {
                Image(nsImage: icon)
            } else {
                Image(systemName: account.provider.symbolName)
            }
        }

        private var rowSubtitle: String {
            var parts = [account.provider.displayName]
            if account.autoDetected == true {
                parts.append(String(localized: "detected automatically"))
            }
            return parts.joined(separator: " · ")
        }
    }
}

extension Account {
    func withEnabled(_ enabled: Bool) -> Account {
        var copy = self
        copy.enabled = enabled
        return copy
    }
}

struct AccountEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// The account being edited. For a new account this is a template
    /// carrying a fresh id; for an existing one it carries the saved id.
    let account: Account
    let isNew: Bool

    @State private var name: String
    @State private var provider: ProviderKind
    @State private var monthlyBudget: String
    @State private var apiKey: String
    @State private var consoleCookies: String
    @State private var enabled: Bool

    init(account: Account, isNew: Bool) {
        self.account = account
        self.isNew = isNew
        _name = State(initialValue: account.name)
        _provider = State(initialValue: account.provider)
        _monthlyBudget = State(initialValue: account.monthlyBudget.map { String(format: "%.0f", $0) } ?? "")
        _apiKey = State(initialValue: "")
        _consoleCookies = State(initialValue: "")
        _enabled = State(initialValue: account.enabled)
    }

    private var showsBudget: Bool {
        provider.requiresManualBudget || provider == .mistral
    }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Account") {
                    TextField("Name", text: $name, prompt: Text("My OpenAI account"))
                    Picker("Provider", selection: $provider) {
                        ForEach(ProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    Toggle("Enabled", isOn: $enabled)
                }

                Section {
                    if provider.requiresAPIKey {
                        SecureField("API key", text: $apiKey, prompt: placeholderKey)
                    }
                    if provider == .mistralVibe {
                        SecureField("Console cookies", text: $consoleCookies,
                                    prompt: Text("ory_session_…; csrftoken=…"))
                        if !isNew, model.consoleCookies(for: account) != nil {
                            Button("Clear stored session", role: .destructive) {
                                model.clearConsoleCookies(for: account)
                                consoleCookies = ""
                            }
                            .font(.caption)
                        }
                    }
                    Text(provider.helpText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Credentials")
                } footer: {
                    Text(keyFooter)
                        .font(.caption)
                }

                if showsBudget {
                    Section {
                        TextField("Monthly budget", text: $monthlyBudget, prompt: Text("50"))
                        Text(budgetHelp)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Budget")
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if !isNew {
                    Button("Remove", role: .destructive) {
                        model.removeAccount(account)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .padding(12)
        }
        .frame(width: 460, height: 420)
    }

    private var placeholderKey: Text {
        switch provider {
        case .openai: Text("sk-admin-…")
        case .anthropic: Text("sk-ant-admin…")
        case .mistral: Text("Admin API key")
        case .mistralVibe: Text("")
        case .openrouter: Text("sk-or-v1-…")
        case .chatgpt: Text("")
        }
    }

    private var keyFooter: String {
        if provider == .mistralVibe {
            if !isNew, model.consoleCookies(for: account) != nil {
                return String(localized: "A console session is stored in the Keychain. Enter a new one only to replace it: sign in at admin.mistral.ai, then copy the Cookie header of any request, or the ory_session_* and csrftoken rows from DevTools → Application → Cookies.")
            }
            return String(localized: "Usually only needed if the CLI key cannot read usage: sign in at admin.mistral.ai, then copy a request's Cookie header (DevTools → Network), or the ory_session_* and csrftoken rows from DevTools → Application → Cookies — both paste formats work.")
        }
        if provider == .chatgpt {
            return String(localized: "Usage is read from the login created by the Codex CLI (codex login). Nothing to paste.")
        }
        if !isNew, model.apiKey(for: account) != nil {
            return String(localized: "A key is stored in the Keychain. Enter a new one only to replace it.")
        }
        return String(localized: "The key never leaves your Mac except to call the provider.")
    }

    private var budgetHelp: String {
        switch provider {
        case .openai:
            String(localized: "OpenAI does not expose your organization budget, so month-to-date spend is measured against this budget.")
        case .anthropic:
            String(localized: "Anthropic does not expose your budget, so month-to-date spend is measured against this budget.")
        case .mistral:
            String(localized: "Used as a fallback when the organization has no configured monthly spend limit.")
        case .mistralVibe, .openrouter, .chatgpt:
            ""
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!isNew || !provider.requiresAPIKey || !apiKey.isEmpty)
            && (monthlyBudget.isEmpty || Double(monthlyBudget) != nil)
    }

    private func save() {
        var final = account
        final.name = name.trimmingCharacters(in: .whitespaces)
        final.provider = provider
        final.monthlyBudget = Double(monthlyBudget)
        final.enabled = enabled

        if isNew {
            model.addAccount(final, apiKey: apiKey)
        } else {
            model.updateAccount(final,
                                apiKey: apiKey.isEmpty ? nil : apiKey,
                                consoleCookies: consoleCookies.isEmpty ? nil : consoleCookies)
        }
        dismiss()
    }
}
