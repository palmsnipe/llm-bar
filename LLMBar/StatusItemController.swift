import AppKit
import SwiftUI

/// Owns the status bar items and the dropdown popover. Pure AppKit, because
/// MenuBarExtra cannot express a variable number of status items.
/// Supports one combined item or one item per enabled account, each with
/// its provider's monochrome icon and remaining percentage.
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private var items: [NSStatusItem] = []
    private var structureSignature = ""
    /// Kept untyped (as NSViewController) since the SwiftUI generic from
    /// .environment() is unnamed; only .view is needed.
    private let hostingController: NSViewController
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = hostingController
        return popover
    }()

    init(model: AppModel) {
        self.model = model
        hostingController = NSHostingController(
            rootView: MenuContentView().environment(model)
        )
        super.init()
        // Selector-based so deinit can unregister without touching isolated
        // state. Delivery is synchronous on the posting (main) thread, so
        // status items never show stale values.
        NotificationCenter.default.addObserver(
            self, selector: #selector(modelChanged),
            name: .llmbarModelChanged, object: model
        )
        rebuild()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func modelChanged(_ notification: Notification) {
        rebuild()
    }

    // MARK: - Items

    internal var statusButtons: [NSStatusBarButton] {
        items.compactMap(\.button)
    }

    internal var popoverIsShown: Bool {
        popover.isShown
    }

    internal var popoverContentSize: NSSize {
        popover.contentSize
    }

    func rebuild() {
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
        button.sendAction(on: [.leftMouseUp])
        button.image = provider.flatMap(BrandIcons.image(for:))
        button.imagePosition = .imageLeft
    }

    private func updateTitles() {
        let accounts = model.statusBarAccounts
        let perAccount = model.statusBarMode == .perAccount && !accounts.isEmpty

        for (index, item) in items.enumerated() {
            guard let button = item.button else { continue }
            if perAccount, accounts.indices.contains(index) {
                let account = accounts[index]
                button.title = model.statusBarText(for: account)
                button.toolTip = model.statusBarToolTip(for: account)
            } else {
                button.title = model.statusBarText
                button.toolTip = nil
            }
        }
    }

    // MARK: - Dropdown popover

    @objc func statusItemClicked(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }

        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        // The hosting view only lays out once attached to the popover's
        // window, so measure afterwards and correct the popover size.
        let height = hostingController.view.fittingSize.height
        popover.contentSize = NSSize(width: 360, height: max(height, 120))
    }
}
