import AppKit
import SwiftUI
import ApplicationServices

enum Permissions {
    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

/// A per-user LaunchAgent: starts the app at login and restarts it if it ever crashes
/// (choosing Quit from the menu exits cleanly, so it is not restarted).
enum LoginItem {
    static let label = "local.mousecontrol"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func setEnabled(_ on: Bool) {
        guard on else {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }
        guard let exe = Bundle.main.executablePath else { return }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            log.error("Could not write login item: \(String(describing: error))")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var permissionTimer: Timer?
    static let showSettingsNotification = Notification.Name("local.mousecontrol.showSettings")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "Mouse Control")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let store = ConfigStore.shared
        store.onChange = { MouseController.shared.configChanged($0) }
        MouseController.shared.start(config: store.config)

        if store.isFirstRun {
            LoginItem.setEnabled(true)
        }
        if !AXIsProcessTrusted() {
            Permissions.requestAccessibility()
            watchForAccessibility()
        }
        if store.isFirstRun { showSettings() }

        DistributedNotificationCenter.default().addObserver(forName: Self.showSettingsNotification, object: nil, queue: .main) { [weak self] _ in
            self?.showSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        MouseController.shared.shutdown()
    }

    private func watchForAccessibility() {
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard AXIsProcessTrusted() else { return }
            t.invalidate()
            self?.permissionTimer = nil
            MouseController.shared.permissionsChanged()
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = MouseController.shared.status
        var title = s.connected ? s.name : "Mouse not connected"
        if let b = s.battery { title += "  —  \(b)%\(s.charging ? " (charging)" : "")" }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        if let p = s.problem { menu.addItem(withTitle: p, action: nil, keyEquivalent: "").isEnabled = false }
        if !AXIsProcessTrusted() {
            menu.addItem(withTitle: "Grant Accessibility permission…", action: #selector(grantAccessibility), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit Mouse Control", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func grantAccessibility() {
        Permissions.requestAccessibility()
        Permissions.openAccessibility()
        watchForAccessibility()
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView()
                .environmentObject(ConfigStore.shared)
                .environmentObject(MouseController.shared.status)
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Mouse Control"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 460, height: 760))
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
