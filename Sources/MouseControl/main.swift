import AppKit

// Only one copy may drive the mouse. A second launch just asks the running one to show its window.
let bundleID = Bundle.main.bundleIdentifier ?? "local.mousecontrol"
let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .filter { $0.processIdentifier != getpid() }
if !others.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        AppDelegate.showSettingsNotification, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
