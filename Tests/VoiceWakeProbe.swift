import AppKit
import Carbon

@main struct WakeProbe {
    @MainActor static func main() {
        precondition(VoiceWake.modifiers([]) == [])
        precondition(VoiceWake.modifiers(.maskAlternate) == .option)
        precondition(VoiceWake.modifiers([.maskAlternate,.maskShift,.maskCommand,.maskControl]) == [.option,.shift,.command,.control])
        let left = CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x20))
        let right = CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x40))
        var hold = VoiceOptionHold()
        func sample(_ flags: CGEventFlags, _ time: Double, _ count: UInt32 = 10, app: pid_t = 42, eligible: Bool = true) -> Bool {
            hold.sample(flags: flags, time: time, keys: count, app: app, eligible: eligible)
        }
        for key in [left, right] {
            let other = key == left ? right : left
            var taps = OptionDoubleTap()
            func tap(_ first: Double, flags: CGEventFlags, keys: UInt32 = 0, secure: Bool = false, length: Double = 0.1) -> Bool {
                precondition(!taps.sample(flags:flags, time:first, keys:keys, app:1, eligible:!secure))
                return taps.sample(flags:[], time:first+length, keys:keys, app:1, eligible:!secure)
            }
            precondition(!tap(0, flags:key) && tap(0.25, flags:key))
            precondition(!tap(1, flags:key) && !tap(1.2, flags:other))
            precondition(!tap(2, flags:key) && !tap(2.2, flags:key, keys:1))
            precondition(!tap(3, flags:key) && !tap(3.2, flags:key, secure:true))
            precondition(!tap(4, flags:key, length:0.32) && !tap(4.4, flags:key))
            precondition(!sample([], 0) && !sample(key, 0) && !sample(key, 0.29) && sample(key, 0.31))
            precondition(hold.matches(key) && !hold.matches(other) && !sample(key, 1))
            for flags in [left.union(right), key.union(.maskControl), key.union(.maskShift), key.union(.maskCommand), key.union(.maskSecondaryFn)] {
                precondition(!sample([], 0) && !sample(flags, 1) && !sample(flags, 2) && !sample(key, 3))
            }
            precondition(!sample([], 0) && !sample(key, 1) && !sample([], 1.1))
            precondition(!sample(key, 2) && !sample(key, 3, 11) && !sample(key, 4, 11))
            precondition(!sample([], 0) && !sample(key, 1) && !sample(other, 2))
            precondition(!sample([], 0) && !sample(key, 1) && !sample(key, 2, app: 43))
            precondition(!sample([], 0) && !sample(key, 1) && !sample(key, 2, eligible: false))
        }
        print("PASS both Option keys, single trigger, shortcuts, tap, switching sides, focus, secure input")
        guard CommandLine.arguments.contains("--switch") else { return }
        _ = NSApplication.shared
        let previous = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        defer { TISSelectInputSource(previous) }
        let abc = TISCreateInputSourceList([kTISPropertyInputSourceID as String: "com.apple.keylayout.ABC"] as CFDictionary, false).takeRetainedValue() as! [TISInputSource]
        precondition(TISSelectInputSource(abc.first!) == noErr)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        precondition(InputSourceSetup.currentID() == "com.apple.keylayout.ABC")
        guard let source = InputSourceSetup.sources(enabledOnly: true).first else { fatalError() }
        precondition(TISSelectInputSource(source) == noErr)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        print("ABC ->", InputSourceSetup.currentID() ?? "none")
        precondition(InputSourceSetup.currentID()?.contains("Imemodoki") == true)
    }
}
