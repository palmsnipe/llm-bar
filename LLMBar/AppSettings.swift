import AppKit

/// Opens the app's Settings scene. `SettingsLink` / `openSettings` are
/// unreliable inside a MenuBarExtra window, so this drives the NSApplication
/// action that the Settings scene registers.
enum AppSettings {
    @MainActor
    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        if NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) { return }
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
}
