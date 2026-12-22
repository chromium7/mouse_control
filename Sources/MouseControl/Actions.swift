import AppKit
import CoreGraphics

/// Performs button actions by posting synthetic events. Requires Accessibility permission.
enum ActionRunner {
    /// Tag put on every event we post, so our own scroll tap leaves them alone.
    static let marker: Int64 = 0x4D_43_54_4C
    private static let source = CGEventSource(stateID: .hidSystemState)

    /// Apps that act on mouse buttons 4/5 themselves (or where ⌘[ / ⌘] means something else, like
    /// outdent in editors). Everywhere else Back/Forward is sent as ⌘[ / ⌘], which Safari, Finder,
    /// Xcode, App Store, System Settings etc. understand.
    private static let nativeNavigationApps = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.mozilla.", "app.zen-browser.",
        "org.chromium.Chromium", "com.microsoft.VSCode", "com.todesktop.", "com.jetbrains.",
        "dev.zed.", "com.sublimetext.", "com.apple.Terminal", "com.googlecode.iterm2",
        "com.mitchellh.ghostty", "dev.warp.",
    ]
    /// Back/Forward presses that went out as mouse buttons, so the release matches.
    private static var heldAsMouseButton = Set<ActionKind>()

    private static func frontAppUsesMouseButtons() -> Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return true }
        return nativeNavigationApps.contains { id.hasPrefix($0) }
    }

    private static func navigate(_ kind: ActionKind, down: Bool) {
        let button = CGMouseButton(rawValue: kind == .back ? 3 : 4)!
        if down {
            if frontAppUsesMouseButtons() {
                heldAsMouseButton.insert(kind)
                postMouse(button, down: true)
            } else {
                tapKey(kind == .back ? 33 : 30, flags: .maskCommand)  // ⌘[ / ⌘]
            }
        } else if heldAsMouseButton.remove(kind) != nil {
            postMouse(button, down: false)
        }
    }

    static func press(_ a: ButtonAction) {
        switch a.kind {
        case .leftClick: postMouse(.left, down: true)
        case .rightClick: postMouse(.right, down: true)
        case .middleClick: postMouse(.center, down: true)
        case .back, .forward: navigate(a.kind, down: true)
        case .shortcut:
            if let s = a.shortcut { postKey(CGKeyCode(s.keyCode), flags: CGEventFlags(rawValue: s.flags), down: true) }
        default: fire(a.kind)
        }
    }

    static func release(_ a: ButtonAction) {
        switch a.kind {
        case .leftClick: postMouse(.left, down: false)
        case .rightClick: postMouse(.right, down: false)
        case .middleClick: postMouse(.center, down: false)
        case .back, .forward: navigate(a.kind, down: false)
        case .shortcut:
            if let s = a.shortcut { postKey(CGKeyCode(s.keyCode), flags: CGEventFlags(rawValue: s.flags), down: false) }
        default: break
        }
    }

    static func click(_ a: ButtonAction) {
        press(a)
        release(a)
    }

    /// One-shot actions (fired on press).
    private static func fire(_ kind: ActionKind) {
        switch kind {
        case .missionControl:
            if !dock("com.apple.expose.awake") { open("/System/Applications/Mission Control.app") }
        case .appExpose: _ = dock("com.apple.expose.front.awake")
        case .showDesktop: _ = dock("com.apple.showdesktop.awake")
        case .launchpad:
            if FileManager.default.fileExists(atPath: "/System/Applications/Apps.app") {
                open("/System/Applications/Apps.app")
            } else if !dock("com.apple.launchpad.toggle") {
                open("/System/Applications/Launchpad.app")
            }
        case .desktopLeft: tapKey(123, flags: [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .desktopRight: tapKey(124, flags: [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .toggleWheelMode: MouseController.shared.toggleWheelMode()
        case .playPause: mediaKey(16)
        case .nextTrack: mediaKey(17)
        case .previousTrack: mediaKey(18)
        case .volumeUp: mediaKey(0)
        case .volumeDown: mediaKey(1)
        case .mute: mediaKey(7)
        default: break
        }
    }

    // MARK: - Event helpers

    private static func post(_ e: CGEvent?) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    private static func postMouse(_ button: CGMouseButton, down: Bool) {
        let location = CGEvent(source: nil)?.location ?? .zero
        let type: CGEventType
        switch button {
        case .left: type = down ? .leftMouseDown : .leftMouseUp
        case .right: type = down ? .rightMouseDown : .rightMouseUp
        default: type = down ? .otherMouseDown : .otherMouseUp
        }
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button)
        e?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
        post(e)
    }

    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags, down: Bool) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        e?.flags = flags
        post(e)
    }

    private static func tapKey(_ code: CGKeyCode, flags: CGEventFlags) {
        postKey(code, flags: flags, down: true)
        postKey(code, flags: flags, down: false)
    }

    private static func mediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            post(e?.cgEvent)
        }
    }

    private static func open(_ path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }

    private typealias DockNotify = @convention(c) (CFString, Int32) -> Void
    private static let dockNotify: DockNotify? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard let h = dlopen(path, RTLD_LAZY), let sym = dlsym(h, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: DockNotify.self)
    }()

    private static func dock(_ name: String) -> Bool {
        guard let f = dockNotify else { return false }
        f(name as CFString, 0)
        return true
    }
}

extension Shortcut {
    init?(event e: NSEvent) {
        guard let cg = e.cgEvent else { return nil }
        let keep: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn, .maskNumericPad]
        let flags = cg.flags.intersection(keep)
        var label = ""
        if flags.contains(.maskControl) { label += "⌃" }
        if flags.contains(.maskAlternate) { label += "⌥" }
        if flags.contains(.maskShift) { label += "⇧" }
        if flags.contains(.maskCommand) { label += "⌘" }
        label += Self.keyName(e.keyCode) ?? (e.charactersIgnoringModifiers?.uppercased() ?? "?")
        self.init(keyCode: e.keyCode, flags: flags.rawValue, label: label)
    }

    private static func keyName(_ code: UInt16) -> String? {
        let names: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return names[code]
    }
}
