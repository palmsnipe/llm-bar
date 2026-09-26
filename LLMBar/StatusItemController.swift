import AppKit
import SwiftUI

/// Owns the status bar items and the dropdown panel. Pure AppKit, because
/// MenuBarExtra cannot express a variable number of status items.
/// Supports one combined item or one item per enabled account, each with
/// its provider's monochrome icon and remaining percentage.
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private var items: [NSStatusItem] = []
    private var structureSignature = ""
    private var panel: NSPanel?
    private var eventMonitors: [Any] = []

    init(model: AppModel) {
        self.model = model
        super.init()
        rebuild()
        observe()
    }

    // MARK: - Observation

    private func observe() {
        withObservationTracking {
            _ = model.statusBarMode
            _ = model.statusBarAccounts
            _ = model.states
            _ = model.accounts
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.rebuild()
                self?.observe()
            }
        }
    }

    // MARK: - Items

    private func rebuild() {
        let accounts = model.statusBarAccounts
        let signature = model.statusBarMode.rawValue + "|"
            + accounts.map(\.id.uuidString).joined(separator: ",")
        if signature != structureSignature {
            structureSignature = signature
            rebuildItems(accounts: accounts)
        }
        updateTitles()
    }

    private func rebuildItems(accounts: [Account]) {
        for item in items {
            NSStatusBar.system.removeStatusItem(item)
        }
        items = []

        let perAccount = model.statusBarMode == .perAccount && !accounts.isEmpty
        if perAccount {
            for account in accounts {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                configure(item, provider: account.provider)
                items.append(item)
            }
        } else {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            configure(item, provider: nil)
            items.append(item)
        }
        updateTitles()
    }

    private func configure(_ item: NSStatusItem, provider: ProviderKind?) {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.image = provider.flatMap(BrandIcons.image(for:))
        button.imagePosition = .imageLeft
        button.appearance = nil
    }

    private func updateTitles() {
        let accounts = model.statusBarAccounts
        let perAccount = model.statusBarMode == .perAccount && !accounts.isEmpty

        for (index, item) in items.enumerated() {
            guard let button = item.button else { continue }
            if perAccount, accounts.indices.contains(index) {
                button.title = model.statusBarText(for: accounts[index])
            } else {
                button.title = model.statusBarText
            }
        }
    }

    // MARK: - Dropdown panel

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if panel?.isVisible == true {
            closePanel()
            return
        }
        showPanel(from: sender)
    }

    private func showPanel(from button: NSStatusBarButton) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        if let hosting = panel.contentViewController as? NSHostingController<MenuContentView> {
            let size = hosting.view.fittingSize
            panel.setContentSize(size)
        }

        guard let buttonWindow = button.window,
              let screen = buttonWindow.screen
        else { return }
        let buttonFrame = button.convert(NSRect(origin: .zero, size: button.bounds.size), to: nil)
        let screenFrame = buttonWindow.convertToScreen(buttonFrame)
        let size = panel.frame.size

        var origin = NSPoint(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.minY - size.height - 6
        )
        origin.x = max(screen.visibleFrame.minX + 4, min(origin.x, screen.visibleFrame.maxX - size.width - 4))
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        installMonitors()
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingController(
            rootView: MenuContentView().environment(model)
        )
        let panel = NSPanel(contentViewController: hosting)
        panel.styleMask = [.borderless, .nonactivatingPanel]
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func closePanel() {
        panel?.orderOut(nil)
        removeMonitors()
    }

    // MARK: - Outside-click dismissal

    private func installMonitors() {
        removeMonitors()

        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { // Escape
                    self.closePanel()
                }
                return event
            }
            // Clicks inside the panel or on a status item are handled normally;
            // anything else closes the panel.
            let isPanel = event.window === self.panel
            let isStatusItem = items.contains { event.window === $0.button?.window }
            if !isPanel && !isStatusItem {
                self.closePanel()
            }
            return event
        }

        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }

        eventMonitors = [local, global].compactMap { $0 }
    }

    private func removeMonitors() {
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors = []
    }
}
