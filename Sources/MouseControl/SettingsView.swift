import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var store: ConfigStore
    @EnvironmentObject var status: MouseStatus
    @State private var loginItem = LoginItem.isEnabled
    @State private var dpi: Double = 1000

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "computermouse.fill")
                    Text(status.connected ? status.name : "Mouse not connected")
                    Spacer()
                    if let b = status.battery {
                        Text("\(b)%\(status.charging ? " ⚡︎" : "")").foregroundStyle(.secondary)
                    }
                }
                if let p = status.problem {
                    Text(p).foregroundStyle(.red).font(.callout)
                }
            }

            Section("Buttons") {
                ForEach(MouseButton.allCases) { b in
                    ActionPicker(title: b == .gesture && store.config.gesturesEnabled ? "Thumb button (click)" : b.title,
                                 action: store.binding(for: b), allowDefault: true)
                }
            }

            Section("Thumb button gestures") {
                Toggle("Hold thumb button and move the mouse", isOn: $store.config.gesturesEnabled)
                if store.config.gesturesEnabled {
                    ForEach(GestureDirection.allCases) { d in
                        ActionPicker(title: d.title, action: store.binding(for: d), allowDefault: false)
                    }
                }
            }

            Section("Pointer") {
                LabeledContent("Speed (DPI)") {
                    HStack {
                        Slider(value: $dpi, in: 200...4000, step: 50) { editing in
                            if !editing { store.config.dpi = Int(dpi) }
                        }
                        Text("\(Int(dpi))").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
            }

            Section("Scroll wheel") {
                Picker("Direction", selection: $store.config.wheelDirection) {
                    ForEach(ScrollDirection.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Smooth scrolling", isOn: $store.config.smoothScrolling)
                if store.config.smoothScrolling {
                    LabeledContent("Scroll speed") {
                        Slider(value: $store.config.smoothSpeed, in: 0.3...3)
                    }
                }
                Toggle("SmartShift (free-spin when you flick the wheel)", isOn: $store.config.smartShift)
                if store.config.smartShift {
                    LabeledContent("Flick needed") {
                        HStack {
                            Text("Light").font(.caption).foregroundStyle(.secondary)
                            Slider(value: Binding(get: { Double(store.config.smartShiftThreshold) },
                                                  set: { store.config.smartShiftThreshold = Int($0) }),
                                   in: 1...50, step: 1)
                            Text("Hard").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Thumb wheel") {
                Picker("Direction", selection: $store.config.thumbDirection) {
                    ForEach(ScrollDirection.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Speed") {
                    Slider(value: $store.config.thumbSpeed, in: 0.25...4)
                }
            }

            Section {
                Toggle("Open at login", isOn: $loginItem)
                    .onChange(of: loginItem) { LoginItem.setEnabled($0) }
                if !AXIsProcessTrusted() {
                    HStack {
                        Text("Button actions need Accessibility permission.").font(.callout)
                        Spacer()
                        Button("Open Settings") { Permissions.openAccessibility() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 500, idealHeight: 760)
        .onAppear { dpi = Double(store.config.dpi) }
    }
}

struct ActionPicker: View {
    let title: String
    @Binding var action: ButtonAction
    let allowDefault: Bool

    var body: some View {
        HStack {
            Picker(title, selection: $action.kind) {
                ForEach(Array(ActionKind.groups.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider() }
                    ForEach(group.filter { allowDefault || $0 != .native }) { k in
                        Text(k.title).tag(k)
                    }
                }
            }
            if action.kind == .shortcut {
                ShortcutRecorder(shortcut: $action.shortcut)
            }
        }
    }
}

struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Type shortcut…" : (shortcut?.label ?? "Record")) {
            recording ? stop() : start()
        }
        .frame(minWidth: 90)
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53, e.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stop()  // Esc cancels
            } else if let s = Shortcut(event: e) {
                shortcut = s
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
    }
}
