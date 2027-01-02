import AppKit
import Carbon

// Only sample modifier state and the number of key-down events, never key contents.
struct VoiceOptionHold {
    private var started: TimeInterval?
    private var count: UInt32 = 0
    private var owner: pid_t = 0
    private var blocked = false
    private var side: UInt64 = 0

    func matches(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskAlternate) && side != 0 && flags.rawValue & 0x60 == side
    }

    mutating func sample(flags: CGEventFlags, time: TimeInterval, keys: UInt32, app: pid_t, eligible: Bool) -> Bool {
        guard flags.contains(.maskAlternate) else {
            self = VoiceOptionHold()
            return false
        }
        // NX_DEVICELALTKEYMASK and NX_DEVICERALTKEYMASK.
        let pressed = flags.rawValue & 0x60
        guard !blocked, pressed == 0x20 || pressed == 0x40,
              flags.intersection([.maskControl, .maskShift, .maskCommand, .maskSecondaryFn]).isEmpty,
              eligible, app > 0 else {
            blocked = true
            return false
        }
        guard let started else {
            side = pressed
            self.started = time
            count = keys
            owner = app
            return false
        }
        guard matches(flags), count == keys, owner == app else { blocked = true; return false }
        guard time - started >= 0.3 else { return false }
        blocked = true
        return true
    }
}

struct OptionDoubleTap {
    private var down: TimeInterval?
    private var previous: TimeInterval?
    private var side: UInt64 = 0
    private var count: UInt32 = 0
    private var owner: pid_t = 0
    private var blocked = false

    mutating func sample(flags: CGEventFlags, time: TimeInterval, keys: UInt32, app: pid_t, eligible: Bool) -> Bool {
        let pressed = flags.contains(.maskAlternate)
        let key = flags.rawValue & 0x60
        if !eligible || app <= 0 || !flags.intersection([.maskControl,.maskCommand,.maskShift,.maskSecondaryFn]).isEmpty ||
            (pressed && key != 0x20 && key != 0x40) || (down != nil && (keys != count || app != owner || (pressed && key != side))) {
            previous = nil
            down = nil
            blocked = pressed
            return false
        }
        if !pressed {
            blocked = false
            guard let start = down else { return false }
            down = nil
            guard time - start < 0.27 else { previous = nil; return false }
            if let first = previous, time - first <= 0.45 { previous = nil; return true }
            previous = time
        } else if !blocked && down == nil {
            if key != side || keys != count || app != owner { previous = nil }
            down = time
            side = key
            count = keys
            owner = app
        }
        return false
    }
}

@MainActor enum VoiceWake {
    private static var hold = VoiceOptionHold()
    private static var pending: (app: pid_t, keys: UInt32, deadline: TimeInterval)?
    private static var tracking = false

    private static var taps = OptionDoubleTap()
    private static var allowABC = true
    private static var onHistory: () -> Void = {}
    private static var onNoClient: () -> Void = {}
    private static var onModifiers: (NSEvent.ModifierFlags) -> Void = { _ in }
    private static var timer: Timer?

    static func modifiers(_ flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }

    static func start(fromABC: Bool, history: @escaping () -> Void, noClient: @escaping () -> Void,
                      modifiers: @escaping (NSEvent.ModifierFlags) -> Void = { _ in }) {
        allowABC = fromABC
        onHistory = history
        onNoClient = noClient
        onModifiers = modifiers
        guard timer == nil else { return }
        let pollTimer = Timer(timeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated { poll() }
        }
        pollTimer.tolerance = 0.005
        timer = pollTimer
        RunLoop.main.add(pollTimer, forMode: .common)
    }

    private static var keys: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }
    private static var app: pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func poll() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let pressed = flags.contains(.maskAlternate)
        // Reuse this sample for the currently active IMK controller instead
        // of a second permanent 20 Hz timer. Deliver key-up before history
        // handling, including when an IMK flagsChanged event was missed.
        onModifiers(modifiers(flags))
        guard pressed || tracking else { return }
        let time = now, pid = app, count = keys
        let eligible = !IsSecureEventInputEnabled()
        let tapped = taps.sample(flags:flags, time:time, keys:count, app:pid, eligible:eligible)
        tracking = pressed
        if !pressed {
            hold = VoiceOptionHold()
            pending = nil
            if tapped, isABC() || InputSourceSetup.currentID() == InputSourceSetup.identifier { onHistory() }
            return
        }
        guard hold.sample(flags:flags, time:time, keys:count, app:pid, eligible:eligible) else { return }
        let abc = isABC()
        guard abc ? allowABC : InputSourceSetup.currentID() == InputSourceSetup.identifier else { return }
        pending = (pid, count, time + 1.5)
        if abc {
            guard let source = InputSourceSetup.sources(enabledOnly:true).first,
                  TISSelectInputSource(source) == noErr else { pending = nil; return }
        }
        // A window without a text client may never activate an IMK controller.
        DispatchQueue.main.asyncAfter(deadline:.now() + (abc ? 0.5 : 0.16)) {
            guard pending?.deadline == time + 1.5, consume() else { return }
            onNoClient()
        }
    }

    private static func isABC() -> Bool {
        InputSourceSetup.currentID() == "com.apple.keylayout.ABC"
    }

    static func consume() -> Bool {
        guard let request = pending else { return false }
        pending = nil
        return request.app == app && request.keys == keys && now <= request.deadline &&
            !IsSecureEventInputEnabled() && VoiceInput.modifiers == .option &&
            hold.matches(CGEventSource.flagsState(.combinedSessionState))
    }
}
