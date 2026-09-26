import AppKit
import SwiftUI

/// Owns the settings window. The SwiftUI `Settings` scene never registers
/// its window action in a MenuBarExtra-only app, so `SettingsLink` and the
/// `showSettingsWindow:` selector are both dead ends; hosting the view in a
/// plain NSWindow always works.
@MainActor
enum AppSettings {
    private static var windowController: NSWindowController?

    static func open(model: AppModel) {
        if let windowController, let window = windowController.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hostingController = NSHostingController(
            rootView: SettingsView().environment(model)
        )
        let window = NSWindow(contentViewController: hostingController)
        window.title = String(localized: "LLM Bar Settings")
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 580, height: 470))
        window.isReleasedWhenClosed = false
        window.center()

        let controller = NSWindowController(window: window)
        windowController = controller
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
