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
                    .overlay(paceMark(at: snapshot.proratedUsedFraction))
                Text(snapshot.unit.usedText(used: snapshot.used, limit: snapshot.limit))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(snapshot.meters, id: \.label) { meter in
                    meterView(meter)
                }
                if let detail = snapshot.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func meterView(_ meter: UsageMeter) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(meter.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(meter.remainingPercent)% left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: meter.usedFraction)
                .tint(tint(for: 1 - meter.usedFraction))
                .controlSize(.small)
                .overlay(paceMark(at: meter.proratedUsedFraction))
            Text(meter.unit.usedText(used: meter.used, limit: meter.limit))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 3)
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

    /// A vertical tick on the progress track marking where "on pace" usage
    /// would be at the current time — the prorated share of the quota
    /// period. Fill past the tick means the quota is being spent faster
    /// than the calendar.
    private func paceMark(at fraction: Double?) -> some View {
        GeometryReader { proxy in
            if let fraction, proxy.size.width > 0 {
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1.5, height: proxy.size.height + 3)
                    .position(x: proxy.size.width * fraction,
                              y: proxy.size.height / 2)
            }
        }
        .allowsHitTesting(false)
    }

    private func resetText(for date: Date?) -> String {
        guard let date else { return String(localized: "No reset") }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        let interval = date.timeIntervalSince(Date())
        guard let text = formatter.string(from: interval) else { return String(localized: "Resets soon") }
        return String(localized: "Resets in \(text)")
    }
}
