import Foundation
import CoreGraphics
import SwiftUI

/// The reprogrammable controls on the MX Master 2S, keyed by HID++ control ID.
enum MouseButton: UInt16, CaseIterable, Identifiable {
    case middle = 0x52
    case back = 0x53
    case forward = 0x56
    case gesture = 0xC3
    case modeShift = 0xC4

    var id: UInt16 { rawValue }
    var key: String { String(describing: self) }

    var title: String {
        switch self {
        case .middle: return "Wheel click"
        case .back: return "Back button"
        case .forward: return "Forward button"
        case .gesture: return "Thumb button"
        case .modeShift: return "Button below wheel"
        }
    }
}

enum GestureDirection: String, CaseIterable, Identifiable {
    case up, down, left, right
    var id: String { rawValue }
    var title: String {
        switch self {
        case .up: return "Hold + move up"
        case .down: return "Hold + move down"
        case .left: return "Hold + move left"
        case .right: return "Hold + move right"
        }
    }
}

enum ActionKind: String, CaseIterable, Codable, Identifiable {
    case native, none
    case leftClick, rightClick, middleClick, back, forward
    case missionControl, appExpose, showDesktop, launchpad, desktopLeft, desktopRight
    case toggleWheelMode
    case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute
    case shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .native: return "Default"
        case .none: return "Do nothing"
        case .leftClick: return "Left click"
        case .rightClick: return "Right click"
        case .middleClick: return "Middle click"
        case .back: return "Back"
        case .forward: return "Forward"
        case .missionControl: return "Mission Control"
        case .appExpose: return "App Exposé"
        case .showDesktop: return "Show Desktop"
        case .launchpad: return "Apps (Launchpad)"
        case .desktopLeft: return "Previous desktop"
        case .desktopRight: return "Next desktop"
        case .toggleWheelMode: return "Toggle ratchet / free-spin"
        case .playPause: return "Play / Pause"
        case .nextTrack: return "Next track"
        case .previousTrack: return "Previous track"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .mute: return "Mute"
        case .shortcut: return "Keyboard shortcut…"
        }
    }

    /// Menu groups, separated by dividers in the picker.
    static let groups: [[ActionKind]] = [
        [.native, .none],
        [.leftClick, .rightClick, .middleClick, .back, .forward],
        [.missionControl, .appExpose, .showDesktop, .launchpad, .desktopLeft, .desktopRight],
        [.toggleWheelMode],
        [.playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute],
        [.shortcut],
    ]
}

struct Shortcut: Codable, Hashable {
    var keyCode: UInt16
    var flags: UInt64
    var label: String
}

struct ButtonAction: Codable, Hashable {
    var kind: ActionKind
    var shortcut: Shortcut? = nil

    static let native = ButtonAction(kind: .native)
    static func of(_ kind: ActionKind) -> ButtonAction { ButtonAction(kind: kind) }
}

enum ScrollDirection: String, Codable, CaseIterable, Identifiable {
    case standard, natural
    var id: String { rawValue }
    var title: String { self == .standard ? "Standard" : "Natural" }
}

struct Config: Codable, Equatable {
    var buttons: [String: ButtonAction] = [:]
    var gesturesEnabled = true
    var gestures: [String: ButtonAction] = [
        GestureDirection.up.rawValue: .of(.missionControl),
        GestureDirection.down.rawValue: .of(.appExpose),
        GestureDirection.left.rawValue: .of(.desktopLeft),
        GestureDirection.right.rawValue: .of(.desktopRight),
    ]
    var dpi = 1000
    var wheelDirection = ScrollDirection.standard
    var smoothScrolling = false
    var smoothSpeed = 1.0
    var smartShift = true
    var smartShiftThreshold = 16
    var thumbDirection = ScrollDirection.standard
    var thumbSpeed = 1.0

    static let defaultButtons: [String: ButtonAction] = [
        MouseButton.back.key: .of(.back),
        MouseButton.forward.key: .of(.forward),
        MouseButton.gesture.key: .of(.missionControl),
    ]

    init() {
        buttons = Self.defaultButtons
    }

    func action(for b: MouseButton) -> ButtonAction { buttons[b.key] ?? .native }
    mutating func setAction(_ a: ButtonAction, for b: MouseButton) { buttons[b.key] = a }
    func gesture(_ d: GestureDirection) -> ButtonAction { gestures[d.rawValue] ?? .of(.none) }
    mutating func setGesture(_ a: ButtonAction, for d: GestureDirection) { gestures[d.rawValue] = a }

    /// Whether the app has to take over this control (instead of letting the mouse behave natively).
    func isDiverted(_ b: MouseButton) -> Bool {
        if b == .gesture && gesturesEnabled { return true }
        return action(for: b).kind != .native
    }

    // Decode tolerantly so that adding settings later never wipes a saved config.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Buttons never set by the user pick up the current defaults; an explicit choice (even "Default") is kept.
        let saved = try c.decodeIfPresent([String: ButtonAction].self, forKey: .buttons) ?? [:]
        buttons = buttons.merging(saved) { _, user in user }
        gesturesEnabled = try c.decodeIfPresent(Bool.self, forKey: .gesturesEnabled) ?? gesturesEnabled
        gestures = try c.decodeIfPresent([String: ButtonAction].self, forKey: .gestures) ?? gestures
        dpi = try c.decodeIfPresent(Int.self, forKey: .dpi) ?? dpi
        wheelDirection = try c.decodeIfPresent(ScrollDirection.self, forKey: .wheelDirection) ?? wheelDirection
        smoothScrolling = try c.decodeIfPresent(Bool.self, forKey: .smoothScrolling) ?? smoothScrolling
        smoothSpeed = try c.decodeIfPresent(Double.self, forKey: .smoothSpeed) ?? smoothSpeed
        smartShift = try c.decodeIfPresent(Bool.self, forKey: .smartShift) ?? smartShift
        smartShiftThreshold = try c.decodeIfPresent(Int.self, forKey: .smartShiftThreshold) ?? smartShiftThreshold
        thumbDirection = try c.decodeIfPresent(ScrollDirection.self, forKey: .thumbDirection) ?? thumbDirection
        thumbSpeed = try c.decodeIfPresent(Double.self, forKey: .thumbSpeed) ?? thumbSpeed
    }
}

/// Holds the settings, saves them to ~/Library/Application Support/MouseControl/config.json.
final class ConfigStore: ObservableObject {
    static let shared = ConfigStore()

    @Published var config: Config {
        didSet {
            guard config != oldValue else { return }
            save()
            onChange?(config)
        }
    }
    var onChange: ((Config) -> Void)?
    let isFirstRun: Bool

    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MouseControl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.url), let c = try? JSONDecoder().decode(Config.self, from: data) {
            config = c
            isFirstRun = false
        } else {
            config = Config()
            isFirstRun = true
            save()
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(config) { try? data.write(to: Self.url, options: .atomic) }
    }

    func binding(for b: MouseButton) -> Binding<ButtonAction> {
        Binding(get: { self.config.action(for: b) }, set: { self.config.setAction($0, for: b) })
    }

    func binding(for d: GestureDirection) -> Binding<ButtonAction> {
        Binding(get: { self.config.gesture(d) }, set: { self.config.setGesture($0, for: d) })
    }
}

enum SystemPrefs {
    /// The system-wide "Natural scrolling" switch (shared by trackpad and mouse on macOS).
    static var naturalScrolling: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let v = CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication)
        return (v as? Bool) ?? true
    }
}
