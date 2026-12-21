import AppKit
import CoreGraphics
import QuartzCore

/// Event tap that adjusts thumb-wheel (horizontal, non-trackpad) scroll events: direction and speed.
/// macOS has no device-level setting for this, and the thumb wheel has no HID++ feature on the MX Master 2S.
final class ThumbWheelTap {
    static let shared = ThumbWheelTap()

    /// Multiplier applied to horizontal wheel deltas. Negative inverts. Only touched on the main thread.
    var factor: Double = 1
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isActive: Bool { tap != nil }

    func setEnabled(_ on: Bool) {
        if on, tap == nil { install() }
        if !on, tap != nil { uninstall() }
    }

    private func install() {
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, _ in
            ThumbWheelTap.shared.handle(type, event)
        }, userInfo: nil) else {
            log.error("Could not create scroll event tap (Accessibility permission missing?)")
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    private func uninstall() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel,
              factor != 1,
              event.getIntegerValueField(.eventSourceUserData) != ActionRunner.marker,
              // Trackpads and Magic Mouse send continuous, phased events; a wheel does not.
              event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
              event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0,
              event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0,
              !event.flags.contains(.maskShift),
              event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0,
              event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0
        else { return Unmanaged.passUnretained(event) }

        let h = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let point = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        guard h != 0 || fixed != 0 else { return Unmanaged.passUnretained(event) }

        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((Double(h) * factor).rounded()))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed * factor)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: point * factor)
        return Unmanaged.passUnretained(event)
    }
}

/// Turns high-resolution wheel reports (diverted over HID++) into smooth pixel scrolling.
final class SmoothScroller {
    private var remainder = 0.0
    private var lastTime: CFTimeInterval = 0
    private var velocity = 0.0  // notches per second, smoothed
    private static let source = CGEventSource(stateID: .hidSystemState)

    /// `notches` is signed: positive = wheel rolled away from you.
    func scroll(notches: Double, natural: Bool, speed: Double) {
        let now = CACurrentMediaTime()
        let dt = now - lastTime
        lastTime = now
        if dt > 0.25 || dt <= 0 {
            velocity = 0
            remainder = 0
        } else {
            velocity = 0.7 * velocity + 0.3 * (abs(notches) / dt)
        }
        let acceleration = 1 + min(5, velocity / 12)
        let pixels = notches * 32 * speed * acceleration * (natural ? -1 : 1) + remainder
        let whole = pixels.rounded(.towardZero)
        remainder = pixels - whole
        guard whole != 0,
              let e = CGEvent(scrollWheelEvent2Source: Self.source, units: .pixel, wheelCount: 1,
                              wheel1: Int32(whole), wheel2: 0, wheel3: 0)
        else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.eventSourceUserData, value: ActionRunner.marker)
        e.post(tap: .cghidEventTap)
    }
}
