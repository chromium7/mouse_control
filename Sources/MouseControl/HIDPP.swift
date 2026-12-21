import Foundation
import IOKit.hid

/// HID++ 2.0 feature IDs used by this app.
enum Feature: UInt16, CaseIterable {
    case root = 0x0000
    case battery = 0x1000
    case reprogControls = 0x1B04
    case wirelessStatus = 0x1D4B
    case smartShift = 0x2110
    case hiResWheel = 0x2121
    case adjustableDPI = 0x2201
}

enum HIDPPError: Error, CustomStringConvertible {
    case timeout
    case sendFailed(IOReturn)
    case device(UInt8)
    case unsupported(Feature)

    var description: String {
        switch self {
        case .timeout: return "The mouse did not answer"
        case .sendFailed(let r): return String(format: "Could not send to the mouse (0x%X)", r)
        case .device(let code): return "The mouse rejected a request (error \(code))"
        case .unsupported(let f): return String(format: "Feature 0x%04X not supported", f.rawValue)
        }
    }
}

/// A thread whose only job is to run a CFRunLoop that IOKit HID callbacks are delivered on.
/// Keeping HID off the main thread lets the main thread block (e.g. at quit) without deadlocking requests.
final class HIDThread: Thread {
    private(set) var runLoop: CFRunLoop!
    private let started = DispatchSemaphore(value: 0)

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        var ctx = CFRunLoopSourceContext()
        let keepAlive = CFRunLoopSourceCreate(nil, 0, &ctx)
        CFRunLoopAddSource(runLoop, keepAlive, .defaultMode)
        started.signal()
        CFRunLoopRun()
    }

    func startAndWait() -> CFRunLoop {
        name = "MouseControl.HID"
        start()
        started.wait()
        return runLoop
    }
}

/// One HID++ device reached directly over Bluetooth (device index 0xFF, long reports only).
final class HIDPPDevice {
    static let softwareID: UInt8 = 0x0A
    let device: IOHIDDevice
    let productName: String

    /// Called on the HID thread for every unsolicited HID++ report (software ID 0).
    var onNotification: (([UInt8]) -> Void)?

    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private let lock = NSLock()
    private var waiter: Waiter?
    private let requestLock = NSLock()

    private final class Waiter {
        let feature: UInt8
        let fnSw: UInt8
        let done = DispatchSemaphore(value: 0)
        var response: [UInt8]?
        var error: UInt8?
        init(feature: UInt8, fnSw: UInt8) { self.feature = feature; self.fnSw = fnSw }
    }

    init(device: IOHIDDevice) {
        self.device = device
        productName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech mouse"
    }

    deinit { buffer.deallocate() }

    func open() -> IOReturn {
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else { return r }
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { ctx, _, _, _, reportID, report, length in
            guard let ctx, reportID == 0x10 || reportID == 0x11, length >= 4 else { return }
            let me = Unmanaged<HIDPPDevice>.fromOpaque(ctx).takeUnretainedValue()
            var bytes = Array(UnsafeBufferPointer(start: report, count: length))
            if bytes.count < 20 { bytes += [UInt8](repeating: 0, count: 20 - bytes.count) }
            me.handle(bytes)
        }, Unmanaged.passUnretained(self).toOpaque())
        return r
    }

    func close() {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, nil, nil)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func handle(_ r: [UInt8]) {
        lock.lock()
        if let w = waiter {
            if r[2] == w.feature && r[3] == w.fnSw {
                w.response = Array(r[4...])
                waiter = nil
                lock.unlock()
                w.done.signal()
                return
            }
            if (r[2] == 0xFF || r[2] == 0x8F) && r[3] == w.feature && r[4] == w.fnSw {
                w.error = r[5]
                waiter = nil
                lock.unlock()
                w.done.signal()
                return
            }
        }
        lock.unlock()
        if r[3] & 0x0F == 0 { onNotification?(r) }
    }

    /// Sends a request and waits for its answer. Never call this on the HID thread.
    @discardableResult
    func request(feature: UInt8, function: UInt8, params: [UInt8] = [], timeout: TimeInterval = 2) throws -> [UInt8] {
        requestLock.lock()
        defer { requestLock.unlock() }

        let fnSw = (function << 4) | Self.softwareID
        var report = [UInt8](repeating: 0, count: 20)
        report[0] = 0x11
        report[1] = 0xFF
        report[2] = feature
        report[3] = fnSw
        for (i, b) in params.prefix(16).enumerated() { report[4 + i] = b }

        let w = Waiter(feature: feature, fnSw: fnSw)
        lock.lock(); waiter = w; lock.unlock()

        let sent = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, report, report.count)
        guard sent == kIOReturnSuccess else {
            lock.lock(); if waiter === w { waiter = nil }; lock.unlock()
            throw HIDPPError.sendFailed(sent)
        }
        if w.done.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock(); if waiter === w { waiter = nil }; lock.unlock()
            throw HIDPPError.timeout
        }
        if let e = w.error { throw HIDPPError.device(e) }
        return w.response ?? []
    }
}

/// A connected mouse plus the feature table it reported.
final class LogiMouse {
    let hid: HIDPPDevice
    private let lock = NSLock()
    private var indexByFeature: [Feature: UInt8] = [:]
    private var featureByIndex: [UInt8: Feature] = [:]
    var wheelMultiplier = 8

    init(hid: HIDPPDevice) { self.hid = hid }

    func discoverFeatures() throws {
        var found: [Feature: UInt8] = [.root: 0]
        for f in Feature.allCases where f != .root {
            let r = try hid.request(feature: 0, function: 0, params: [UInt8(f.rawValue >> 8), UInt8(f.rawValue & 0xFF)])
            if r[0] != 0 { found[f] = r[0] }
        }
        lock.lock()
        indexByFeature = found
        featureByIndex = Dictionary(uniqueKeysWithValues: found.map { ($1, $0) })
        lock.unlock()
    }

    func index(_ f: Feature) -> UInt8? {
        lock.lock(); defer { lock.unlock() }
        return indexByFeature[f]
    }

    func feature(at index: UInt8) -> Feature? {
        lock.lock(); defer { lock.unlock() }
        return featureByIndex[index]
    }

    func supports(_ f: Feature) -> Bool { index(f) != nil }

    @discardableResult
    func call(_ f: Feature, _ function: UInt8, _ params: [UInt8] = [], timeout: TimeInterval = 2) throws -> [UInt8] {
        guard let i = index(f) else { throw HIDPPError.unsupported(f) }
        return try hid.request(feature: i, function: function, params: params, timeout: timeout)
    }
}
