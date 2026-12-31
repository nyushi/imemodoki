import AppKit
import Carbon

// Only sample modifier state and the number of key-down events, never key contents.
struct LeftOptionHold {
    private var started: TimeInterval?
    private var count: UInt32 = 0
    private var owner: pid_t = 0
    private var blocked = false

    mutating func sample(flags: CGEventFlags, time: TimeInterval, keys: UInt32, app: pid_t, eligible: Bool) -> Bool {
        guard flags.contains(.maskAlternate) else {
            self = LeftOptionHold()
            return false
        }
        // NX_DEVICELALTKEYMASK and NX_DEVICERALTKEYMASK.
        guard !blocked, flags.rawValue & 0x60 == 0x20,
              flags.intersection([.maskControl, .maskShift, .maskCommand, .maskSecondaryFn]).isEmpty,
              eligible, app > 0 else {
            blocked = true
            return false
        }
        guard let started else {
            self.started = time
            count = keys
            owner = app
            return false
        }
        guard count == keys, owner == app else { blocked = true; return false }
        guard time - started >= 0.3 else { return false }
        blocked = true
        return true
    }
}

@MainActor enum VoiceWake {
    private static var hold = LeftOptionHold()
    private static var pending: (app: pid_t, keys: UInt32, deadline: TimeInterval)?
    private static var tracking = false

    static func start() {
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { poll() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
    }

    private static var keys: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }
    private static var app: pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func poll() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        if !flags.contains(.maskAlternate) {
            if tracking {
                hold = LeftOptionHold()
                pending = nil
                tracking = false
            }
            return
        }
        let first = !tracking
        tracking = true
        if first && !isABC() {
            _ = hold.sample(flags: flags, time: now, keys: 0, app: 0, eligible: false)
            return
        }
        guard hold.sample(flags: flags, time: now, keys: keys, app: app, eligible: !IsSecureEventInputEnabled()),
              isABC(), let source = InputSourceSetup.sources(enabledOnly: true).first else { return }
        // Selection can synchronously activate the input controller.
        pending = (app, keys, now + 1.5)
        if TISSelectInputSource(source) != noErr { pending = nil }
    }

    private static func isABC() -> Bool {
        InputSourceSetup.currentID() == "com.apple.keylayout.ABC"
    }

    static func consume() -> Bool {
        guard let request = pending else { return false }
        pending = nil
        return request.app == app && request.keys == keys && now <= request.deadline &&
            !IsSecureEventInputEnabled() && VoiceInput.modifiers == .option &&
            CGEventSource.flagsState(.combinedSessionState).rawValue & 0x60 == 0x20
    }
}
