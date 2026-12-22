import AppKit
import IOKit.hid
import os

let log = Logger(subsystem: "local.mousecontrol", category: "app")

/// What the UI shows about the mouse. Only mutated on the main thread.
final class MouseStatus: ObservableObject {
    @Published var connected = false
    @Published var name = "MX Master"
    @Published var battery: Int?
    @Published var charging = false
    @Published var problem: String?
}

/// Finds the mouse, pushes the settings to it, and turns its HID++ notifications into actions.
final class MouseController {
    static let shared = MouseController()
    let status = MouseStatus()

    /// All blocking HID++ requests run here, serially.
    private let work = DispatchQueue(label: "local.mousecontrol.work")
    private var hidLoop: CFRunLoop!
    private var manager: IOHIDManager!

    private let lock = NSLock()
    private var _mouse: LogiMouse?
    private var mouse: LogiMouse? {
        get { lock.lock(); defer { lock.unlock() }; return _mouse }
        set { lock.lock(); _mouse = newValue; lock.unlock() }
    }
    private var _config = Config()
    private var config: Config {
        get { lock.lock(); defer { lock.unlock() }; return _config }
        set { lock.lock(); _config = newValue; lock.unlock() }
    }
    private var applyGeneration = 0
    private var permissionPoll: Timer?

    // Button / gesture state: main thread only.
    private var pressed = Set<UInt16>()
    private var gesture: (dx: Int, dy: Int, fired: Bool)?
    private let smooth = SmoothScroller()
    private static let gestureThreshold = 60

    // MARK: - Lifecycle

    func start(config: Config) {
        self.config = config
        hidLoop = HIDThread().startAndWait()

        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x046D] as CFDictionary)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            Unmanaged<MouseController>.fromOpaque(ctx!).takeUnretainedValue().deviceAdded(device)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            Unmanaged<MouseController>.fromOpaque(ctx!).takeUnretainedValue().deviceRemoved(device)
        }, me)
        IOHIDManagerScheduleWithRunLoop(manager, hidLoop, CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if r != kIOReturnSuccess { log.error("IOHIDManagerOpen: \(r)") }
        CFRunLoopWakeUp(hidLoop)

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("SwipeScrollDirectionDidChangeNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateThumbTap()
            self?.scheduleApply(delay: 0.2)
        }
    }

    func configChanged(_ c: Config) {
        config = c
        updateThumbTap()
        scheduleApply(delay: 0.15)
    }

    /// Hands the mouse back to its built-in behaviour (called at quit).
    func shutdown() {
        let done = DispatchSemaphore(value: 0)
        work.async { [self] in
            if let m = mouse { restoreNative(m) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
    }

    // MARK: - Device discovery (HID thread)

    private func deviceAdded(_ device: IOHIDDevice) {
        let maxOut = IOHIDDeviceGetProperty(device, kIOHIDMaxOutputReportSizeKey as CFString) as? Int ?? 0
        guard maxOut >= 20, mouse == nil else { return }

        let hid = HIDPPDevice(device: device)
        let r = hid.open()
        guard r == kIOReturnSuccess else {
            log.error("Open \(hid.productName): \(r)")
            if r == kIOReturnNotPermitted {
                IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                setProblem("Allow Mouse Control under Privacy & Security → Input Monitoring")
                retryWhenPermitted()
            }
            return
        }
        let m = LogiMouse(hid: hid)
        hid.onNotification = { [weak self, weak m] report in
            guard let self, let m else { return }
            self.handleNotification(report, from: m)
        }
        work.async { [self] in
            do {
                try m.discoverFeatures()
                guard m.supports(.reprogControls) || m.supports(.adjustableDPI) else {
                    hid.close()
                    return
                }
                if let caps = try? m.call(.hiResWheel, 0), caps[0] > 0 { m.wheelMultiplier = Int(caps[0]) }
                mouse = m
                log.info("Connected \(hid.productName)")
                DispatchQueue.main.async {
                    self.status.connected = true
                    self.status.name = hid.productName
                    self.status.problem = nil
                    self.updateThumbTap()
                }
                readBattery(m)
                apply(config, to: m)
            } catch {
                log.error("Setup failed: \(String(describing: error))")
                hid.close()
                setProblem("Could not talk to the mouse: \(error)")
            }
        }
    }

    /// Polls until Input Monitoring is granted, then connects to the mouse without needing a restart.
    private func retryWhenPermitted() {
        DispatchQueue.main.async { [self] in
            guard permissionPoll == nil else { return }
            permissionPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                guard let self, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }
                t.invalidate()
                self.permissionPoll = nil
                CFRunLoopPerformBlock(self.hidLoop, CFRunLoopMode.defaultMode.rawValue) {
                    IOHIDManagerOpen(self.manager, IOOptionBits(kIOHIDOptionsTypeNone))
                    let devices = (IOHIDManagerCopyDevices(self.manager) as? Set<IOHIDDevice>) ?? []
                    devices.forEach(self.deviceAdded)
                }
                CFRunLoopWakeUp(self.hidLoop)
            }
        }
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        guard let m = mouse, m.hid.device == device else { return }
        mouse = nil
        m.hid.close()
        log.info("Disconnected")
        DispatchQueue.main.async { [self] in
            pressed.removeAll()
            gesture = nil
            status.connected = false
            status.battery = nil
            updateThumbTap()
        }
    }

    // MARK: - Applying settings (work queue)

    private func scheduleApply(delay: TimeInterval) {
        lock.lock(); applyGeneration += 1; let gen = applyGeneration; lock.unlock()
        work.asyncAfter(deadline: .now() + delay) { [self] in
            lock.lock(); let current = applyGeneration; lock.unlock()
            guard gen == current, let m = mouse else { return }
            apply(config, to: m)
        }
    }

    private func apply(_ c: Config, to m: LogiMouse) {
        let systemNatural = SystemPrefs.naturalScrolling
        // Taking over a control only makes sense if we can post events; otherwise leave it native.
        let canAct = AXIsProcessTrusted()
        func attempt(_ what: String, _ body: () throws -> Void) {
            do { try body() } catch { log.error("\(what): \(String(describing: error))") }
        }

        attempt("DPI") {
            let dpi = max(200, min(4000, c.dpi))
            try m.call(.adjustableDPI, 3, [0, UInt8(dpi >> 8), UInt8(dpi & 0xFF)])
        }
        attempt("SmartShift") {
            // wheelMode 0 = leave as is; autoDisengage 0xFF = never switch to free-spin by itself.
            let threshold = c.smartShift ? UInt8(max(1, min(50, c.smartShiftThreshold))) : 0xFF
            try m.call(.smartShift, 1, [0, threshold, 0])
        }
        attempt("Wheel") {
            var mode: UInt8 = 0
            if c.smoothScrolling && canAct {
                mode = 0x03  // report to us over HID++, high resolution
            } else if (c.wheelDirection == .natural) != systemNatural {
                mode = 0x04  // firmware inverts, so macOS' global setting is cancelled out for this mouse only
            }
            try m.call(.hiResWheel, 2, [mode])
        }
        if m.supports(.reprogControls) {
            for b in MouseButton.allCases {
                attempt("Button \(b)") {
                    var flags: UInt8 = 0x02 | (canAct && c.isDiverted(b) ? 0x01 : 0)
                    if b == .gesture { flags |= 0x20 | (canAct && c.gesturesEnabled ? 0x10 : 0) }
                    try m.call(.reprogControls, 3, [UInt8(b.rawValue >> 8), UInt8(b.rawValue & 0xFF), flags, 0, 0])
                }
            }
        }
        log.info("Settings applied (accessibility: \(canAct))")
    }

    private func restoreNative(_ m: LogiMouse) {
        for b in MouseButton.allCases {
            var flags: UInt8 = 0x02
            if b == .gesture { flags |= 0x20 }
            _ = try? m.call(.reprogControls, 3, [UInt8(b.rawValue >> 8), UInt8(b.rawValue & 0xFF), flags, 0, 0], timeout: 0.5)
        }
        let c = config
        if c.smoothScrolling {
            let invert = (c.wheelDirection == .natural) != SystemPrefs.naturalScrolling
            _ = try? m.call(.hiResWheel, 2, [invert ? 0x04 : 0], timeout: 0.5)
        }
    }

    private func readBattery(_ m: LogiMouse) {
        guard let r = try? m.call(.battery, 0) else { return }
        updateBattery(level: Int(r[0]), state: r[2])
    }

    func toggleWheelMode() {
        work.async { [self] in
            guard let m = mouse, let r = try? m.call(.smartShift, 0) else { return }
            _ = try? m.call(.smartShift, 1, [r[0] == 2 ? 1 : 2, 0, 0])
        }
    }

    // MARK: - Notifications (HID thread → main)

    private func handleNotification(_ r: [UInt8], from m: LogiMouse) {
        guard let feature = m.feature(at: r[2]) else { return }
        let event = r[3] >> 4
        let p = Array(r[4...])
        switch (feature, event) {
        case (.reprogControls, 0):
            var cids = Set<UInt16>()
            for i in stride(from: 0, to: 8, by: 2) {
                let cid = UInt16(p[i]) << 8 | UInt16(p[i + 1])
                if cid != 0 { cids.insert(cid) }
            }
            DispatchQueue.main.async { self.buttonsChanged(cids) }
        case (.reprogControls, 1):
            let dx = Int(Int16(bitPattern: UInt16(p[0]) << 8 | UInt16(p[1])))
            let dy = Int(Int16(bitPattern: UInt16(p[2]) << 8 | UInt16(p[3])))
            DispatchQueue.main.async { self.gestureMoved(dx: dx, dy: dy) }
        case (.hiResWheel, 0):
            let hiRes = p[0] & 0x10 != 0
            let delta = Int(Int16(bitPattern: UInt16(p[1]) << 8 | UInt16(p[2])))
            let notches = Double(delta) / Double(hiRes ? m.wheelMultiplier : 1)
            DispatchQueue.main.async {
                let c = ConfigStore.shared.config
                self.smooth.scroll(notches: notches, natural: c.wheelDirection == .natural, speed: c.smoothSpeed)
            }
        case (.battery, 0):
            updateBattery(level: Int(p[0]), state: p[2])
        case (.wirelessStatus, 0):
            // The mouse reconnected (e.g. woke up); its diversions were reset.
            log.info("Mouse reconnected, re-applying settings")
            scheduleApply(delay: 0.3)
        default:
            break
        }
    }

    // MARK: - Buttons & gestures (main thread)

    private func buttonsChanged(_ now: Set<UInt16>) {
        let down = now.subtracting(pressed)
        let up = pressed.subtracting(now)
        pressed = now
        let c = ConfigStore.shared.config
        for cid in down {
            guard let b = MouseButton(rawValue: cid) else { continue }
            if b == .gesture && c.gesturesEnabled {
                gesture = (0, 0, false)
            } else {
                ActionRunner.press(c.action(for: b))
            }
        }
        for cid in up {
            guard let b = MouseButton(rawValue: cid) else { continue }
            if b == .gesture, let g = gesture {
                gesture = nil
                if !g.fired { ActionRunner.click(c.action(for: b)) }
            } else {
                ActionRunner.release(c.action(for: b))
            }
        }
    }

    private func gestureMoved(dx: Int, dy: Int) {
        guard var g = gesture else { return }
        g.dx += dx
        g.dy += dy
        if !g.fired, max(abs(g.dx), abs(g.dy)) >= Self.gestureThreshold {
            let dir: GestureDirection = abs(g.dx) > abs(g.dy) ? (g.dx > 0 ? .right : .left) : (g.dy > 0 ? .down : .up)
            ActionRunner.click(ConfigStore.shared.config.gesture(dir))
            g.fired = true
        }
        gesture = g
    }

    // MARK: - Helpers

    private func updateThumbTap() {
        let c = config
        let invert = (c.thumbDirection == .natural) != SystemPrefs.naturalScrolling
        let factor = (invert ? -1.0 : 1.0) * c.thumbSpeed
        ThumbWheelTap.shared.factor = factor
        ThumbWheelTap.shared.setEnabled(status.connected && factor != 1 && AXIsProcessTrusted())
    }

    func permissionsChanged() {
        updateThumbTap()
        scheduleApply(delay: 0)
    }

    private func updateBattery(level: Int, state: UInt8) {
        DispatchQueue.main.async {
            self.status.battery = level
            self.status.charging = (1...4).contains(state)
        }
    }

    private func setProblem(_ text: String) {
        DispatchQueue.main.async { self.status.problem = text }
    }
}
