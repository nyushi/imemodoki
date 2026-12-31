import AppKit
import Carbon

@main struct WakeProbe {
    @MainActor static func main() {
        let left = CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x20))
        let right = CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x40))
        var hold = LeftOptionHold()
        func sample(_ flags: CGEventFlags, _ time: Double, _ count: UInt32 = 10, app: pid_t = 42, eligible: Bool = true) -> Bool {
            hold.sample(flags: flags, time: time, keys: count, app: app, eligible: eligible)
        }
        precondition(!sample(left, 0) && !sample(left, 0.29) && sample(left, 0.31) && !sample(left, 1))
        for flags in [right, left.union(right), left.union(.maskControl), left.union(.maskShift), left.union(.maskCommand)] {
            precondition(!sample([], 0) && !sample(flags, 1) && !sample(flags, 2) && !sample(left, 3))
        }
        precondition(!sample([], 0) && !sample(left, 1) && !sample([], 1.1))
        precondition(!sample(left, 2) && !sample(left, 3, 11) && !sample(left, 4, 11))
        precondition(!sample([], 0) && !sample(left, 1) && !sample(left, 2, app: 43))
        precondition(!sample([], 0) && !sample(left, 1) && !sample(left, 2, eligible: false))
        print("PASS left hold, single trigger, right, shortcuts, tap, focus, secure input")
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
