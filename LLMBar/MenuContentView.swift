import SwiftUI

/// The panel that drops down when a status bar item is clicked.
struct MenuContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.accounts.isEmpty {
                emptyState
            } else {
                providerList
            }
            Divider()
            footer
        }
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var providerList: some View {
        VStack(spacing: 10) {
            ForEach(model.accounts) { account in
                AccountRowView(account: account, state: model.state(for: account))
            }
        }
        .padding(12)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("No accounts configured")
                .font(.headline)
            Text("Add an LLM provider in Settings to start tracking usage.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                AppSettings.open(model: model)
            } label: {
                Text("Open Settings")
            }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(24)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if let lastRefresh = model.lastRefresh {
                Text("Updated \(lastRefresh, style: .time)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.refresh()
            } label: {
                if model.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.plain)
            .help("Refresh now")
            Button {
                AppSettings.open(model: model)
            } label: {
                Label("Settings", systemImage: "gear")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .help("Open Settings")
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .help("Quit LLM Bar")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct AccountRowView: View {
    let account: Account
    let state: AccountState

    var body: some View {
        switch state {
        case .loading:
            HStack {
                providerBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(.headline)
                    Text("Loading…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ProgressView()
                    .controlSize(.small)
            }
        case let .failed(message):
            HStack(alignment: .top) {
                providerBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(.headline)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }
                Spacer()
            }
        case let .loaded(snapshot):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    providerBadge
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name).font(.headline)
                        Text(windowSubtitle(for: snapshot))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(snapshot.remainingPercent)% left")
                            .font(.headline)
                            .monospacedDigit()
                        Text(resetText(for: snapshot.resetDate))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                ProgressView(value: snapshot.usedFraction)
                    .tint(tint(for: snapshot.remainingFraction))
                Text(usedText(for: snapshot))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let detail = snapshot.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var providerBadge: some View {
        if let icon = BrandIcons.image(for: account.provider) {
            Image(nsImage: icon)
                .foregroundStyle(.tint)
                .frame(width: 20)
        } else {
            Image(systemName: account.provider.symbolName)
                .foregroundStyle(.tint)
                .frame(width: 20)
        }
    }

    private func tint(for remainingFraction: Double) -> Color {
        switch remainingFraction {
        case ..<0.2: .red
        case ..<0.5: .yellow
        default: .green
        }
    }

    private func windowSubtitle(for snapshot: UsageSnapshot) -> String {
        var parts = [account.provider.displayName]
        if let label = snapshot.label {
            parts.append(label)
        }
        return parts.joined(separator: " · ")
    }

    private func usedText(for snapshot: UsageSnapshot) -> String {
        switch snapshot.unit {
        case .percent:
            return "\(Int(snapshot.used.rounded()))% of the window used"
        case let .currency(code):
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code ?? "USD"
            formatter.maximumFractionDigits = snapshot.limit < 10 ? 2 : 0
            let used = formatter.string(from: NSNumber(value: snapshot.used)) ?? ""
            let limit = formatter.string(from: NSNumber(value: snapshot.limit)) ?? ""
            return "\(used) of \(limit) used"
        }
    }

    private func resetText(for date: Date?) -> String {
        guard let date else { return "No reset" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        let interval = date.timeIntervalSince(Date())
        guard let text = formatter.string(from: interval) else { return "Resets soon" }
        return "Resets in \(text)"
    }
}
