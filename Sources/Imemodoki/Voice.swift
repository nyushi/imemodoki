import Carbon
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
    enum Failure: Error { case unavailable, format, previewUnavailable, bufferOverflow }

    static func transcribe<S: AsyncSequence>(_ audio: S, classic: Bool, fastPreview: Bool, preview: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String where S.Element == AVAudioPCMBuffer {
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

    private static func recognize<M: SpeechModule, S: AsyncSequence>(_ module: M, audio: S,
                                                   preview: @escaping @MainActor (String) -> Void,
                                                   fast: DictationTranscriber? = nil, text: @escaping (M.Result) -> (String, Bool)) async throws -> String where S.Element == AVAudioPCMBuffer {
        guard await AssetInventory.status(forModules: [module]) != .unsupported else { throw Failure.unavailable }
        var modules: [any SpeechModule] = [module]
        if let fast { modules.append(fast) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw fast == nil ? Failure.format : Failure.previewUnavailable
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: modules)
        let queue = AudioBacklog<AnalyzerInput>()
        let abort = JoinedCancellation { await analyzer.cancelAndFinishNow() }
        let value: String
        do {
            value = try await withTaskCancellationHandler {
                do {
                    try await analyzer.start(inputSequence: queue.values)
                } catch {
                    queue.finish()
                    abort.request()
                    await abort.wait()
                    try Task.checkCancellation()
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
                    var submitted = false
                    for try await buffer in audio where buffer.frameLength > 0 {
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
                        if out.frameLength > 0 {
                            // Account for capacity, not just the currently valid frames.
                            let planes = format.isInterleaved ? 1 : Int(format.channelCount)
                            let bytes = Int(out.frameCapacity) * Int(format.streamDescription.pointee.mBytesPerFrame) * planes
                            guard queue.offer(bytes: bytes, make: { AnalyzerInput(buffer: out) }) else {
                                try Task.checkCancellation()
                                throw Failure.bufferOverflow
                            }
                            submitted = true
                        }
                    }
                    queue.finish()
                    try Task.checkCancellation()
                    // Without a first sample the analyzer has no end time to finalize.
                    guard submitted else {
                        abort.request()
                        await abort.wait()
                        return ""
                    }
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    let final = try await result
                    await live.update(final, end: .infinity, authoritative: true, emit: preview)
                    await quick
                    try Task.checkCancellation()
                    await abort.wait()
                    return final
                } catch {
                    queue.finish()
                    abort.request()
                    await abort.wait()
                    throw error
                }
            } onCancel: {
                queue.finish()
                abort.request()
            }
        } catch {
            await abort.wait()
            throw error
        }
        await abort.wait()
        return value
    }
}

// The tap's buffers belong to AVAudioEngine. Copy before returning to the audio thread.
private func capture(into backlog: AudioBacklog<AVAudioPCMBuffer>) -> AVAudioNodeTapBlock {
    { source, _ in
        guard source.frameLength > 0 else { return }
        let size = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
            .reduce(0) { $0 + Int($1.mDataByteSize) }
        backlog.offer(bytes: size) {
            guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
            copy.frameLength = source.frameLength
            for (src, dst) in zip(UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList),
                                  UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
                guard let a = src.mData, let b = dst.mData, dst.mDataByteSize >= src.mDataByteSize else { return nil }
                memcpy(b, a, Int(src.mDataByteSize))
            }
            return copy
        }
    }
}

@MainActor final class VoiceInput {
    private static let chime = loadSound("VoiceStart")
    private static let warning = loadSound("VoiceNoTarget")
    private static func loadSound(_ name: String) -> AVAudioPlayer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.volume = 0.45
        return player
    }
    private var audio: AVAudioEngine?
    private var backlog: AudioBacklog<AVAudioPCMBuffer>?
    private var drainingToken: UUID?
    private var job: Task<Void, Never>?
    private var id = UUID()
    private var rollback: (() -> Void)?
    private var partialText = ""
    private var held = false
    private var lastWarning = -Double.infinity
    var listeningForKeys: Bool { job != nil }
    var finalizing: Bool { job != nil && !held }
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
        p.setAccessibilityLabel("Imemodoki Voice Input")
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
        panel.setAccessibilityLabel("Imemodoki: " + title)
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
    private func show(_ message: String, brief: Bool = false, warning: Bool = false) {
        transcript.stringValue = ""
        layoutPanel(width: max(240, ceil((message as NSString).size(withAttributes:
            [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width) + 84), expanded: false)
        let icon = warning ? "exclamationmark.circle.fill" : (brief ? "info.circle.fill" : "waveform.circle.fill")
        status(message, icon: icon, tint: warning ? .systemOrange : .systemGray)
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
        status("Listening…", icon: "waveform.circle.fill", tint: .systemRed, recording: true)
        clock.textColor = .secondaryLabelColor
        clock.stringValue = "0:00"
        transcript.stringValue = "Listening…"
        transcript.textColor = .secondaryLabelColor
        panel.orderFrontRegardless()
        panel.display()
    }

    var visiblePartial: String? {
        panel.isVisible && !transcript.isHidden && !transcript.visibleRect.isEmpty ? transcript.stringValue : nil
    }

    @available(macOS 26, *)
    func recognize<S: AsyncSequence>(_ stream: S, classic: Bool, live: Bool, fastPreview: Bool = true, rules: VoiceText = VoiceText(words: [:]),
                   valid: @escaping () -> Bool, preview: @escaping (String) -> Void) async throws -> String where S.Element == AVAudioPCMBuffer {
        let token = id
        showRecording(live: live)
        let result = try await JapaneseSpeech.transcribe(stream, classic: classic, fastPreview: live && fastPreview) { [weak self] partial in
            guard let self, self.id == token, !IsSecureEventInputEnabled() else { return }
            let text = rules.apply(partial)
            guard !text.isEmpty else { return }
            self.partialText = text
            guard live, !self.transcript.isHidden, valid(), self.id == token else { return }
            let line = VoiceText.visible(text)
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
        if transcript.isHidden { show("Transcribing…"); return }
        if transcript.stringValue == "Listening…" { transcript.stringValue = "Finishing…" }
        status("Finishing…", icon: "ellipsis.circle.fill", tint: .systemGray)
        panel.display()
    }

    func showCommitted(_ value: String) {
        guard !transcript.isHidden else { panel.orderOut(nil); return }
        transcript.stringValue = VoiceText.visible(value)
        transcript.textColor = .labelColor
        status("Inserted", icon: "checkmark.circle.fill", tint: .systemGreen)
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
        backlog?.finish()
        backlog = nil
    }
    private func failRecording(_ message: String) {
        let partial = partialText
        cancel()
        guard !IsSecureEventInputEnabled() else { return }
        if partial.isEmpty { show(message, brief: true, warning: true) }
        else { VoiceHistory.shared.recoverPartial(partial, reason: message) }
    }

    @discardableResult func cancel() -> Bool {
        let active = job != nil
        guard active else { return false }
        partialText = ""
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
    func warnNoTarget(sound: Bool) {
        guard job == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if sound && now - lastWarning > 0.45 {
            Self.warning?.currentTime = 0
            Self.warning?.play()
        }
        lastWarning = now
        show("Select a text field, then hold Option.", brief: true, warning: true)
    }

    // IMK calls may re-enter this main-actor task while retrieving focus.
    // An old gesture must never stop or attach resources to a newer one.
    private func canPrepare(_ token: UUID, valid: () -> Bool) -> Bool {
        guard id == token, held, job != nil else { return false }
        let ready = !IsSecureEventInputEnabled() && valid() && Self.modifiers == .option
        guard id == token, held, job != nil else { return false }
        guard ready else { cancel(); return false }
        return true
    }

    func press(alreadyHeld: Bool = false, hasTarget: @escaping () -> Bool = { true }, startSound: Bool = true, classic: Bool, livePreview: Bool = true, fastPreview: Bool = true, dictionary: @escaping () -> VoiceText = { VoiceText(words: [:]) }, valid: @escaping () -> Bool, accept: @escaping (String) -> Bool = { _ in true }, preview: @escaping (String) -> Void = { _ in },
               discard: @escaping () -> Void = {}, insert: @escaping (String) -> Bool) {
        guard #available(macOS 26, *) else { return }
        guard job == nil else { return }
        // A cancelled OS speech task can take time to unwind. Never overlap
        // capture/analyzer resources with the previous recording.
        guard drainingToken == nil else {
            show("Previous transcription is still stopping.", brief: true, warning: true)
            return
        }
        partialText = ""
        rollback = discard
        held = true
        id = UUID()
        let token = id
        job = Task { [weak self] in
            if !alreadyHeld { try? await Task.sleep(for: .milliseconds(300)) }
            guard let self, self.id == token else { return }
            defer { if self.drainingToken == token { self.drainingToken = nil } }
            guard self.canPrepare(token, valid: valid) else { return }
            // Do not prompt for microphone access or open the input device without a target.
            // IMK can activate before the editor publishes its selection.
            var ready = hasTarget()
            for _ in 0..<4 {
                if ready { break }
                try? await Task.sleep(for: .milliseconds(40))
                guard self.id == token else { return }
                guard self.canPrepare(token, valid: valid) else { return }
                ready = hasTarget()
            }
            guard self.id == token else { return }
            guard self.canPrepare(token, valid: valid) else { return }
            guard ready else {
                cancel()
                warnNoTarget(sound: startSound)
                return
            }
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                cancel()
                show("Microphone access required.", brief: true)
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            case .authorized: break
            default:
                cancel()
                show("Allow microphone access in System Settings.", brief: true)
                return
            }
            drainingToken = token
            show("Preparing microphone…")
            let cue = startSound ? Self.chime : nil
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                cancel()
                show("Check your microphone.", brief: true)
                return
            }
            guard self.canPrepare(token, valid: valid) else { return }
            let queue = AudioBacklog<AVAudioPCMBuffer>()
            node.installTap(onBus: 0, bufferSize: 512, format: format, block: capture(into: queue))
            do {
                var attached = false
                defer {
                    if !attached {
                        engine.stop()
                        node.removeTap(onBus: 0)
                        queue.finish()
                    }
                }
                guard id == token, held else { return }
                try engine.start()
                guard self.canPrepare(token, valid: valid) else { return }
                audio = engine
                backlog = queue
                attached = true
                cue?.currentTime = 0
                cue?.play()
                guard id == token, held, audio === engine else { return }
                let limit = RecordingLimit(minutes: VoiceHistory.shared.recordingMinutes)
                let started = ProcessInfo.processInfo.systemUptime
                watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.id == token, self.held else { return }
                        let elapsed = Int(ProcessInfo.processInfo.systemUptime - started)
                        let time = String(format: "%d:%02d", elapsed / 60, elapsed % 60)
                        if self.clock.stringValue != time {
                            self.clock.stringValue = time
                            if limit.warning(at: elapsed) { self.clock.textColor = .systemOrange }
                        }
                        if IsSecureEventInputEnabled() { self.cancel(); return }
                        if queue.failed { self.failRecording("Audio processing fell behind. Try again."); return }
                        let currentTarget = valid()
                        guard self.id == token, self.held else { return }
                        if !currentTarget || self.audio?.isRunning != true { self.release() }
                        else if !Self.modifiers.contains(.option) { self.release() }
                        else if limit.expired(at: elapsed) { self.release() }
                    }
                }
                let text = try await recognize(queue.values, classic: classic, live: livePreview, fastPreview: fastPreview, rules: dictionary(),
                                               valid: valid, preview: preview)
                guard id == token else { return }
                guard !IsSecureEventInputEnabled() else { cancel(); return }
                guard !queue.failed else { failRecording("Audio processing fell behind. Try again."); return }
                guard accept(text) else {
                    cancel()
                    show("Terminal input cannot include newlines or control characters.", brief: true, warning: true)
                    return
                }
                guard !text.isEmpty else {
                    failRecording("No speech recognized.")
                    return
                }
                partialText = ""
                let allowed = valid()
                guard id == token else { return }
                if !allowed { rollback?() }
                guard id == token else { return }
                rollback = nil
                job = nil
                held = false
                stop()
                let inserted = VoiceHistory.shared.deliver(text) { allowed && insert(text) }
                guard id == token else { return }
                if inserted { showCommitted(text) }
                else { panel.orderOut(nil) }
            } catch JapaneseSpeech.Failure.bufferOverflow {
                guard id == token else { return }
                failRecording("Audio processing fell behind. Try again.")
            } catch {
                guard id == token else { return }
                failRecording(queue.failed ? "Audio processing fell behind. Try again." : "Check your microphone and Japanese speech model.")
            }
        }
    }
    static var modifiers: NSEvent.ModifierFlags {
        NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
    }
    // Global polling or the IMK event callback can observe the second key-up first.
    // Only retire the pending long press, never a recording or finalization.
    func prepareForHistory() -> Bool {
        if held && audio == nil && !Self.modifiers.contains(.option) { cancel() }
        return job == nil
    }

    func release() {
        guard held else { return }
        held = false
        guard audio != nil else { cancel(); return }
        stop()
        finishing()
        let token = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.id == token, self.finalizing else { return }
            self.failRecording("Transcription timed out. Try again.")
        }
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
