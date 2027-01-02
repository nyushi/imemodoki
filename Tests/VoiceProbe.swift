import AVFoundation
import AppKit

// Pass a Japanese audio file to compare both installed Apple models without a microphone.
@main struct VoiceProbe {
    @MainActor static func checkKeys() {
        for side: UInt in [0x20,0x40,0] {
            var gesture = OptionGesture()
            let option = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | side)
            precondition(gesture.update(option) == .press)
            precondition(gesture.update(.option) == nil)
            precondition(gesture.update([]) == .release)
            precondition(gesture.update([.option,.command]) == .cancel)
            precondition(gesture.update(option) == nil)
            precondition(gesture.update([]) == nil)
            precondition(gesture.update(option) == .press)
            precondition(gesture.update(option, keyDown: true) == .cancel)
            precondition(gesture.update(option) == nil)
            precondition(gesture.update([]) == nil)
        }
        let voice = VoiceInput()
        voice.press(classic: false, valid: { false }, insert: { _ in fatalError() })
        precondition(voice.listeningForKeys)
        precondition(voice.prepareForHistory())
        voice.release()
        precondition(!voice.listeningForKeys)
        precondition(voice.prepareForHistory())
        print("PASS Option")
    }
    @MainActor static func main() async throws {
        guard #available(macOS 26, *) else { return }
        _ = NSApplication.shared
        checkKeys()
        // Releasing Option before the first tap must not block subsequent dictation.
        for classic in [false, true] {
            let (empty, writer) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
            writer.finish()
            let result = try await JapaneseSpeech.transcribe(empty, classic: classic, fastPreview: true)
            precondition(result.isEmpty)
        }
        print("PASS empty recording")
        let rules = VoiceText(words: ["いめもどき":["Imemodoki"], "すらっく":["Slack"], "かいしゃ":["会社","会者"], "おつ":["お疲れ"]])
        precondition(rules.apply("  明日 GitHub Actions を午後 3 時に ") == "明日GitHub Actionsを午後3時に")
        precondition(rules.apply("スラックでいめもどきを使う") == "SlackでImemodokiを使う")
        precondition(rules.apply("かいしゃ おつ 入試") == "かいしゃ おつ 入試")
        precondition(rules.apply("日本語　English only\n次") == "日本語　English only\n次")
        precondition(rules.apply("スラックですか ？") == "Slackですか?")
        precondition(rules.apply("今？ 明日　？ そうですか?") == "今? 明日? そうですか?")
        precondition(VoiceText(words: [:]).apply("大丈夫ですか？") == "大丈夫ですか?")
        precondition(VoiceText(words: ["かくにん":["確認しましたか？"]]).apply("かくにん") == "確認しましたか?")
        precondition(VoiceText(words: [:], questionMark: "？").apply("本当?") == "本当？")
        print("PASS VoiceText")
        for classic in [false, true] {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
            let (stream, sink) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
            let start = Date()
            var updates = [String]()
            let hud = VoiceInput()
            var live = 0
            var previous: Double?
            var intervals = [Double]()
            var finished = false
            let task = Task {
                try await hud.recognize(stream, classic: classic, live: true, fastPreview: !CommandLine.arguments.contains("--single"), valid: { true }) { value in
                    if !finished && !value.isEmpty && updates.last != value {
                        let elapsed = Date().timeIntervalSince(start)
                        if let previous { intervals.append(elapsed - previous) }
                        previous = elapsed
                        if CommandLine.arguments.contains("--trace") { print(String(format: "%.2f", elapsed), value) }
                        if live == 0 { print("first live", Date().timeIntervalSince(start), value) }
                        let clean = VoiceText.clean(value)
                        if !clean.isEmpty {
                            precondition(hud.visiblePartial == VoiceText.visible(clean))
                            live += 1
                        }
                    }
                    updates.append(value)
                }
            }
            while file.framePosition < file.length {
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512)!
                try file.read(into: buffer)
                sink.yield(buffer)
                let delay = Double(file.framePosition) / file.processingFormat.sampleRate - Date().timeIntervalSince(start)
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            }
            finished = true
            print("before release", live, Date().timeIntervalSince(start))
            let last = hud.visiblePartial
            hud.finishing()
            precondition(last != nil && hud.visiblePartial == last)
            let release = Date()
            sink.finish()
            let text = try await task.value
            hud.showCommitted(text)
            precondition(hud.visiblePartial == VoiceText.visible(text))
            print("release to final", Date().timeIntervalSince(release))
            try await Task.sleep(for: .milliseconds(800))
            precondition(hud.visiblePartial == nil)
            guard live >= 2 else { print("FAIL no live updates"); exit(1) }
            if !intervals.isEmpty {
                print("median gap", intervals.sorted()[intervals.count / 2], "max", intervals.max()!)
            }
            print("updates", updates.count, "first", updates.first ?? "")
            precondition(updates.last == text)
            precondition(!updates.contains { $0.contains("？") })
            print(classic ? "Dictation" : "Speech", Date().timeIntervalSince(start), text)
            guard !text.isEmpty else { exit(1) }
        }
    }
}
