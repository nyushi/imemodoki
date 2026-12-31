import AppKit
import AVFoundation
import Speech

// Compare audio timestamps rather than string lengths (kana can collapse into kanji).
@MainActor private final class LiveTranscript {
    private var through = -Double.infinity
    private var primary = false
    private var last = ""
    private var pending: Task<Void, Never>?
    func update(_ value: String, end: Double, authoritative: Bool, emit: @escaping @MainActor (String) -> Void) {
        guard !value.isEmpty, end >= through, end > through || authoritative || !primary else { return }
        through = end
        primary = authoritative
        pending?.cancel()
        guard last != value else { return }
        // Render progress immediately. During a burst from the other model,
        // an earlier, shorter prefix may briefly replace the whole transcript.
        if end.isInfinite || last.isEmpty || value.utf16.count >= last.utf16.count {
            last = value
            emit(value)
            return
        }
        // Delay only a possible rollback, including real kana-to-kanji contractions.
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard let self else { return }
            self.last = value
            emit(value)
        }
    }
}


@available(macOS 26, *)
enum JapaneseSpeech {
    enum Failure: Error { case unavailable, format, previewUnavailable }

    static func transcribe(_ audio: AsyncStream<AVAudioPCMBuffer>, classic: Bool, fastPreview: Bool, preview: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        let japanese = Locale(identifier: "ja_JP")
        if classic {
            let module = DictationTranscriber(locale: japanese, preset: .progressiveShortDictation)
            return try await recognize(module, audio: audio, preview: preview) { (String($0.text.characters), $0.isFinal) }
        }
        if fastPreview, await DictationTranscriber.installedLocales.contains(where: { $0.identifier == japanese.identifier }) {
            let fast = DictationTranscriber(locale: japanese, preset: .progressiveLongDictation)
            let primary = SpeechTranscriber(locale: japanese, preset: .progressiveTranscription)
            do {
                return try await recognize(primary, audio: audio, preview: preview, fast: fast) {
                    (String($0.text.characters), $0.isFinal)
                }
            } catch Failure.previewUnavailable {
                // Retry only before consuming the first audio buffer.
                try Task.checkCancellation()
            }
        }
        let module = SpeechTranscriber(locale: japanese, preset: .progressiveTranscription)
        return try await recognize(module, audio: audio, preview: preview) { (String($0.text.characters), $0.isFinal) }
    }

    private static func recognize<M: SpeechModule>(_ module: M, audio: AsyncStream<AVAudioPCMBuffer>,
                                                   preview: @escaping @MainActor (String) -> Void,
                                                   fast: DictationTranscriber? = nil, text: @escaping (M.Result) -> (String, Bool)) async throws -> String {
        guard await AssetInventory.status(forModules: [module]) != .unsupported else { throw Failure.unavailable }
        var modules: [any SpeechModule] = [module]
        if let fast { modules.append(fast) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw fast == nil ? Failure.format : Failure.previewUnavailable
        }
        let analyzer = SpeechAnalyzer(modules: modules)
        let (inputs, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            sink.finish()
            await analyzer.cancelAndFinishNow()
            if fast != nil { throw Failure.previewUnavailable }
            throw error
        }
        // Feed both modules from the same analyzer. Only the primary produces committed text.
        let live = await LiveTranscript()
        async let quick: Void = {
            guard let fast else { return }
            var prefix = ""
            do {
                for try await item in fast.results {
                    try Task.checkCancellation()
                    let segment = String(item.text.characters)
                    await live.update(prefix + segment, end: item.range.end.seconds, authoritative: false, emit: preview)
                    if item.isFinal { prefix += segment }
                }
            } catch {
                // Preview is optional. Let the primary finish the utterance.
            }
        }()
        async let result: String = {
            var output = ""
            for try await item in module.results {
                try Task.checkCancellation()
                let (segment, final) = text(item)
                await live.update(output + segment, end: item.range.end.seconds, authoritative: true, emit: preview)
                if final { output += segment }
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        do {
            var converter: AVAudioConverter?
            for await buffer in audio {
                try Task.checkCancellation()
                if converter == nil {
                    converter = AVAudioConverter(from: buffer.format, to: format)
                    converter?.primeMethod = .none
                }
                let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
                guard let converter, buffer.format == converter.inputFormat,
                      let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(capacity) + 32)
                else { throw Failure.format }
                var sent = false
                let status = converter.convert(to: out, error: nil) { _, state in
                    if sent { state.pointee = .noDataNow; return nil }
                    sent = true
                    state.pointee = .haveData
                    return buffer
                }
                if status == .error { throw Failure.format }
                if out.frameLength > 0 { sink.yield(AnalyzerInput(buffer: out)) }
            }
            sink.finish()
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let final = try await result
            await live.update(final, end: .infinity, authoritative: true, emit: preview)
            await quick
            return final
        } catch {
            sink.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

// The tap's buffers belong to AVAudioEngine. Copy before returning to the audio thread.
private func capture(into sink: AsyncStream<AVAudioPCMBuffer>.Continuation) -> AVAudioNodeTapBlock {
    { source, _ in
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return }
        copy.frameLength = source.frameLength
        for (src, dst) in zip(UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList),
                              UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
            if let a = src.mData, let b = dst.mData { memcpy(b, a, Int(src.mDataByteSize)) }
        }
        sink.yield(copy)
    }
}

@MainActor final class VoiceInput {
    private var audio: AVAudioEngine?
    private var sink: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var job: Task<Void, Never>?
    private var id = UUID()
    private var rollback: (() -> Void)?
    private var held = false
    var listeningForKeys: Bool { job != nil }
    private var watchdog: Timer?
    private let label = NSTextField(labelWithString: "")
    private let transcript = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private let clock = NSTextField(labelWithString: "")
    private let content = NSView()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 46),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.setAccessibilityLabel("Imemodoki 音声入力")
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        let bounds = NSRect(origin: .zero, size: p.frame.size)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.cornerRadius = 28
            glass.contentView = content
            p.contentView = glass
        } else {
            p.contentView = content
        }
        label.font = .systemFont(ofSize: 14, weight: .medium)
        clock.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        clock.alignment = .right
        clock.textColor = .secondaryLabelColor
        transcript.lineBreakMode = .byTruncatingHead
        transcript.maximumNumberOfLines = 1
        transcript.font = .systemFont(ofSize: 17, weight: .regular)
        transcript.isHidden = true
        for view in [symbol, label, clock, transcript] as [NSView] { content.addSubview(view) }
        return p
    }()
    private func status(_ title: String, icon: String, tint: NSColor, recording: Bool = false) {
        label.stringValue = title
        label.isHidden = !transcript.isHidden
        let config = NSImage.SymbolConfiguration(pointSize: 23, weight: .medium)
            .applying(.init(paletteColors: [.white, tint]))
        symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)?
            .withSymbolConfiguration(config)
        clock.isHidden = !recording && transcript.isHidden
        if !recording, transcript.isHidden { clock.stringValue = "" }
        panel.setAccessibilityLabel("Imemodoki　" + title)
    }
    private func layoutPanel(width: CGFloat, expanded: Bool) {
        let height: CGFloat = 56
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let w = min(width, frame.width - 32)
        panel.setFrame(NSRect(x: round(frame.midX - w / 2), y: frame.minY + min(160, round(frame.height * 0.16)),
                              width: w, height: height), display: false)
        symbol.frame = NSRect(x: 11, y: 11, width: 34, height: 34)
        label.frame = NSRect(x: 54, y: 18, width: w - 74, height: 20)
        clock.frame = NSRect(x: w - 64, y: 18, width: 44, height: 20)
        transcript.frame = NSRect(x: 54, y: 16, width: w - 122, height: 24)
        transcript.isHidden = !expanded
        panel.invalidateShadow()
    }
    private func show(_ message: String, brief: Bool = false) {
        transcript.stringValue = ""
        layoutPanel(width: max(240, ceil((message as NSString).size(withAttributes:
            [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width) + 84), expanded: false)
        status(message, icon: brief ? "info.circle.fill" : "waveform.circle.fill", tint: .systemGray)
        panel.orderFrontRegardless()
        if brief {
            let token = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                if self?.id == token { self?.panel.orderOut(nil) }
            }
        }
    }
    private func showRecording(live: Bool) {
        layoutPanel(width: live ? 520 : 234, expanded: live)
        status("音声入力中", icon: "waveform.circle.fill", tint: .systemRed, recording: true)
        clock.stringValue = "0:00"
        transcript.stringValue = "聞き取り中…"
        transcript.textColor = .secondaryLabelColor
        panel.orderFrontRegardless()
        panel.display()
    }

    var visiblePartial: String? {
        panel.isVisible && !transcript.isHidden && !transcript.visibleRect.isEmpty ? transcript.stringValue : nil
    }

    @available(macOS 26, *)
    func recognize(_ stream: AsyncStream<AVAudioPCMBuffer>, classic: Bool, live: Bool, fastPreview: Bool = true, rules: VoiceText = VoiceText(words: [:]),
                   valid: @escaping () -> Bool, preview: @escaping (String) -> Void) async throws -> String {
        let token = id
        showRecording(live: live)
        let result = try await JapaneseSpeech.transcribe(stream, classic: classic, fastPreview: live && fastPreview) { [weak self] partial in
            guard let self, self.id == token, live, !self.transcript.isHidden, valid() else { return }
            let text = rules.apply(partial)
            guard !text.isEmpty else { return }
            let line = text.replacingOccurrences(of: "\n", with: " ")
            if self.transcript.stringValue != line {
                self.transcript.textColor = .labelColor
                self.transcript.stringValue = line
                self.transcript.displayIfNeeded()
            }
            preview(text)
        }
        return rules.apply(result)
    }

    func finishing() {
        if transcript.isHidden { show("音声を変換中…"); return }
        status("確定中…", icon: "ellipsis.circle.fill", tint: .systemGray)
        panel.display()
    }

    func showCommitted(_ value: String) {
        guard !transcript.isHidden else { panel.orderOut(nil); return }
        transcript.stringValue = value.replacingOccurrences(of: "\n", with: " ")
        transcript.textColor = .labelColor
        status("入力しました", icon: "checkmark.circle.fill", tint: .systemGreen)
        panel.display()
        let token = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.id == token else { return }
            self.panel.orderOut(nil)
            self.transcript.stringValue = ""
            self.transcript.isHidden = true
        }
    }
    private func stop() {
        watchdog?.invalidate()
        watchdog = nil
        audio?.stop()
        audio?.inputNode.removeTap(onBus: 0)
        audio = nil
        sink?.finish()
        sink = nil
    }
    @discardableResult func cancel() -> Bool {
        let active = job != nil
        guard active else { return false }
        held = false
        id = UUID()
        job?.cancel()
        job = nil
        stop()
        panel.orderOut(nil)
        transcript.stringValue = ""
        transcript.isHidden = true
        let undo = rollback
        rollback = nil
        undo?()
        return active
    }
    func press(alreadyHeld: Bool = false, classic: Bool, livePreview: Bool = true, fastPreview: Bool = true, dictionary: @escaping () -> VoiceText = { VoiceText(words: [:]) }, valid: @escaping () -> Bool, preview: @escaping (String) -> Void = { _ in },
               discard: @escaping () -> Void = {}, insert: @escaping (String) -> Bool) {
        guard #available(macOS 26, *) else { return }
        guard job == nil else { return }
        rollback = discard
        held = true
        id = UUID()
        let token = id
        job = Task { [weak self] in
            if !alreadyHeld { try? await Task.sleep(for: .milliseconds(300)) }
            guard let self, self.id == token else { return }
            guard valid(), Self.modifiers == .option else { cancel(); return }
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                cancel()
                show("Imemodoki のマイク使用を許可してください", brief: true)
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            case .authorized: break
            default:
                cancel()
                show("システム設定でマイクを許可してください", brief: true)
                return
            }
            show("Imemodoki　マイクを準備中…")
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                cancel()
                show("マイクを確認してください", brief: true)
                return
            }
            let (stream, writer) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
            audio = engine
            sink = writer
            node.installTap(onBus: 0, bufferSize: 512, format: format, block: capture(into: writer))
            do {
                try engine.start()
                let started = ProcessInfo.processInfo.systemUptime
                watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.id == token, self.held else { return }
                        let elapsed = Int(ProcessInfo.processInfo.systemUptime - started)
                        let time = String(format: "%d:%02d", elapsed / 60, elapsed % 60)
                        if self.clock.stringValue != time { self.clock.stringValue = time }
                        if !valid() { self.cancel() }
                        else if !Self.modifiers.contains(.option) { self.release() }
                        else if ProcessInfo.processInfo.systemUptime - started >= 60 { self.release() }
                    }
                }
                let text = try await recognize(stream, classic: classic, live: livePreview, fastPreview: fastPreview, rules: dictionary(),
                                               valid: valid, preview: preview)
                guard id == token else { return }
                guard valid(), !text.isEmpty else {
                    cancel()
                    if text.isEmpty { show("音声を認識できませんでした", brief: true) }
                    return
                }
                rollback = nil
                job = nil
                held = false
                stop()
                let inserted = insert(text)
                guard id == token else { return }
                if inserted { showCommitted(text) }
                else { panel.orderOut(nil) }
            } catch {
                guard id == token else { return }
                cancel()
                show("マイクと日本語音声モデルを確認してください", brief: true)
            }
        }
    }
    static var modifiers: NSEvent.ModifierFlags {
        NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
    }
    func release() {
        guard held else { return }
        held = false
        guard audio != nil else { cancel(); return }
        stop()
        finishing()
    }
}

// Some text clients never forward flagsChanged to InputMethodKit. Merge notifications
// and samples into one gesture, without rearming after Meta shortcuts until Option is up.
struct OptionGesture {
    enum Action { case press, release, cancel }
    private var down = false
    private var blocked = false
    mutating func update(_ flags: NSEvent.ModifierFlags, keyDown: Bool = false) -> Action? {
        let mods = flags.intersection([.option,.command,.control,.shift])
        if !mods.contains(.option) {
            defer { down = false; blocked = false }
            guard down && !blocked else { return nil }
            return mods.isEmpty && !keyDown ? .release : .cancel
        }
        let first = !down
        down = true
        if keyDown || mods != .option {
            blocked = true
            return .cancel
        }
        return first && !blocked ? .press : nil
    }
}
