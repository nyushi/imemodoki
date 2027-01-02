import Carbon
import InputMethodKit
import KanaKanjiConverterModuleWithDefaultDictionary

struct Settings: Decodable {
    var voice: String?
    var voiceDictionary: Bool?
    var voiceStartSound: Bool?
    var voiceFromABC: Bool?
    var voiceFastPreview: Bool?
    var voicePreview: Bool?
    var voiceInlinePreview: Bool?
    var delay = 350
    var words = ["いめもどき": ["Imemodoki"]]
    var punctuation = [",": "、", ".": "。", "!": "!", "?": "?"]
    static func load() -> Settings {
        let url = URL.homeDirectory.appending(path: "Library/Application Support/Imemodoki/settings.json")
        return (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))) ?? Settings()
    }
}

private extension ComposingText {
    // Resolve an unfinished nasal only for conversion. Keep the original for na/nya.
    var conversionReading: String {
        guard convertTarget.last == "n" else { return convertTarget }
        return String(convertTarget.dropLast()) + "ん"
    }
}

@MainActor final class Engine {
    let converter = KanaKanjiConverter()
    private lazy var predictor = KanaKanjiConverter()
    // The default argument otherwise parses the bundled emoji dictionary on
    // every request. This value is immutable and shared by both converters.
    private lazy var textReplacer = TextReplacer.withDefaultEmojiDictionary()
    let settings = Settings.load()
    let directory = URL.homeDirectory.appending(path: "Library/Application Support/Imemodoki")
    func compose(_ raw: String) -> ComposingText {
        var input = ComposingText()
        input.insertAtCursorPosition(raw.replacingOccurrences(of: "-", with: "ー"), inputStyle: .roman2kana)
        return input
    }
    func direct(_ reading: String) -> ComposingText {
        var input = ComposingText()
        input.insertAtCursorPosition(reading, inputStyle: .direct)
        return input
    }
    func predictions(_ input: ComposingText) -> [Entry] {
        let prefix = input.conversionReading
        guard (2...40).contains(prefix.count),
              prefix.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }) else { return [] }
        let lexicon = (try? Lexicon.shared.load()) ?? Lexicon.Snapshot()
        guard lexicon.prediction != false else { return [] }
        var matches: [Entry] = []
        func add(_ reading: String, _ word: String) {
            guard reading.count > prefix.count, reading.hasPrefix(prefix),
                  !word.isEmpty, !matches.contains(where: { $0.word == word }) else { return }
            matches.append(Entry(reading: reading, word: word))
        }
        var keys = Set(lexicon.words.keys)
        if lexicon.learning != false, let learned = lexicon.learned { keys.formUnion(learned.keys) }
        if lexicon.learning != false, let rule = lexicon.stability, rule.enabled {
            keys.formUnion(rule.pairs.compactMap { $0.value.locked ? $0.key : nil })
        }
        for key in keys.filter({ $0.hasPrefix(prefix) && $0 != prefix }).sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            for word in lexicon.preferred(key) { add(key, word) }
            if matches.count >= 3 { break }
        }
        if matches.count < 3 {
            let result = predictor.requestCandidates(direct(prefix), options: .withDefaultDictionary(
                requireJapanesePrediction: true, requireEnglishPrediction: false,
                keyboardLanguage: .ja_JP, learningType: .nothing,
                memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: textReplacer, metadata: nil))
            for candidate in result.mainResults {
                add(Lexicon.hiragana(candidate.data.map(\.ruby).joined()), candidate.text)
            }
            predictor.stopComposition()
        }
        return Array(matches.prefix(3))
    }

    func candidates(_ input: ComposingText, personal: Bool = true, capture: (([Candidate]) -> Void)? = nil) -> [String] {
        let kana = input.conversionReading
        let target = kana == input.convertTarget ? input : direct(kana)
        let dictionary = personal ? try? Lexicon.shared.load() : nil
        var values = personal ? (dictionary?.preferred(kana) ?? settings.words[kana] ?? []) : []
        let result = converter.requestCandidates(target, options: .withDefaultDictionary(
            requireJapanesePrediction: false, requireEnglishPrediction: false,
            keyboardLanguage: .ja_JP, learningType: .nothing,
            memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: textReplacer, metadata: nil))
        capture?(result.mainResults)
        // Prefer learned words in context only when the converter also proposed
        // that complete sentence. Never splice unrelated readings into a sentence.
        if let dictionary, dictionary.learning != false, dictionary.learned?.isEmpty == false,
           let first = result.mainResults.first {
            let parts = ClauseEditor.split(first, reading: kana)
            if parts.count > 1 {
                let preferred = parts.map { part -> String in
                    let stem = String(part.reading.dropLast(part.suffix.count))
                    guard dictionary.learned?[stem] != nil, let word = dictionary.preferred(stem).first else { return part.text }
                    return word + part.suffix
                }.joined()
                if preferred != first.text, !values.contains(preferred),
                   result.mainResults.contains(where: { $0.text == preferred }) { values.append(preferred) }
            }
        }
        let katakana = kana.applyingTransform(.hiraganaToKatakana, reverse: false) ?? kana
        for value in result.mainResults.map(\.text) + [katakana, kana] where !value.isEmpty && !values.contains(value) {
            values.append(value)
        }
        return values
    }
}

@MainActor private var engine: Engine { Shared.engine }
@MainActor private enum Shared { static let engine = Engine() }
@objc(ImemodokiController)
@MainActor class Controller: IMKInputController {
    private lazy var popup = CandidatePanel()
    private var browsing = false
    private struct Commit {
        let text: String
        let reading: String
        let span: NSRange
    }
    private var usage = Usage()
    private func record(_ counts: Usage, _ client: IMKTextInput, reading: String = "", word: String = "") {
        guard !IsSecureEventInputEnabled(), let app = client.bundleIdentifier(), !app.isEmpty,
              let settings = try? Lexicon.shared.load().agent, settings.collect else { return }
        Analytics.enqueue(counts, app: app, reading: reading, word: word, settings: settings)
    }
    private var recent: Commit?
    private var original: String?
    private var lastKana: TimeInterval?
    private var firstChoice: String?
    private var chosen = false
    private var replacement: NSRange?

    private var input = ComposingText()
    private var hasInput: Bool { !input.convertTarget.isEmpty }
    private var pendingZ = false
    private var beforeZ: String?
    private var display = ""
    private var choices = [String]()
    private var segments: [(length: Int, text: String)] = []
    private var length: Int?
    private var candidateData: [Candidate] = []
    private var editor: ClauseEditor?
    private var savedConversion: (choices: [String], index: Int, browsing: Bool, chosen: Bool)?
    private var remaining: String {
        if let editor { return editor.remaining }
        return String(input.conversionReading.dropFirst(segments.reduce(0) { $0 + $1.length }))
    }
    // Suggestions never change the normal candidate order or the unfinished romaji.
    private var suggestions: [Entry] = []
    private var suggestionIndex: Int?
    private func clearPredictions() {
        suggestions = []
        suggestionIndex = nil
    }
    private func preview(_ client: IMKTextInput) {
        guard !suggestions.isEmpty else { return }
        usage.predictionsShown = 1
        let start = client.markedRange().location
        var anchor = NSRect.zero
        if start != NSNotFound {
            _ = client.attributes(forCharacterIndex:start, lineHeightRectangle:&anchor)
        }
        popup.show(suggestions.map(\.word), index:suggestionIndex ?? -1, prefix:"",
                   reading:input.conversionReading, suffix:"", anchor:anchor, prediction:true) { [weak self] i in
            guard let self, self.suggestions.indices.contains(i) else { return }
            self.suggestionIndex = i
            self.finish(client)
        }
    }
    private func suggest(_ client: IMKTextInput) {
        suggestions = engine.predictions(input).filter { $0.word != display }
        preview(client)
    }
    private func navigatePredictions(_ event: NSEvent, _ client: IMKTextInput,
                                     _ modifiers: NSEvent.ModifierFlags, _ letter: String?) -> Bool {
        let tab = event.keyCode == 48 && (modifiers.isEmpty || modifiers == .shift)
        if tab && suggestions.isEmpty && !browsing && length == nil && input.isAtEndIndex && original == nil {
            suggestions = engine.predictions(input).filter { $0.word != display }
        }
        guard !suggestions.isEmpty else { return false }
        let active = suggestionIndex != nil
        let down = modifiers.isEmpty && event.keyCode == 125
        let up = modifiers.isEmpty && event.keyCode == 126
        let cycle = active && modifiers == .control && (letter == "n" || letter == "p")
        if tab || up || down || cycle {
            cancelPending()
            let backwards = modifiers == .shift || up || (cycle && letter == "p")
            let n = suggestions.count
            let next = ((suggestionIndex ?? (backwards ? 0 : -1)) + (backwards ? -1 : 1) + n) % n
            suggestionIndex = next
            mark(suggestions[next].word, client)
            preview(client)
            return true
        }
        if active {
            if event.keyCode == 53 || (modifiers == .control && (letter == "g" || letter == "[")) {
                resetSelection()
                mark(input.convertTarget, client)
                return true
            }
            if modifiers == .control && ["a","b","f","e","d","h","i","o","k"].contains(letter ?? "")
                || [51,117,123,124,49].contains(event.keyCode) || modifiers == [.control,.shift] {
                input = engine.direct(suggestions[suggestionIndex!].reading)
                resetSelection()
            } else if modifiers.isEmpty, let key = event.characters, key.count == 1,
                      "abcdefghijklmnopqrstuvwxyz-'".contains(key) {
                finish(client)
            }
        } else {
            clearPredictions()
            popup.hide()
        }
        return false
    }
    private func resetSelection() {
        clearPredictions()
        firstChoice = nil
        chosen = false
        browsing = false
        popup.hide()
        editor = nil
        savedConversion = nil
        candidateData = []
        segments = []
        length = nil
        choices = []
    }
    private func showSelection(_ client: IMKTextInput) {
        let head = editor?.head ?? segments.map(\.text).joined()
        let current = choices[index]
        let rest = length.map { String(remaining.dropFirst($0)) } ?? ""
        let tail = editor?.tail ?? rest
        display = head + current + tail
        let active = NSRange(location: head.utf16.count, length: current.utf16.count)
        let text = NSMutableAttributedString(string: display, attributes: [
            .underlineStyle: NSUnderlineStyle.single.rawValue, .markedClauseSegment: 0
        ])
        if length != nil || browsing {
            text.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue,
                                .underlineColor: NSColor.controlAccentColor,
                                .markedClauseSegment: 1], range: active)
            if !tail.isEmpty {
                text.addAttribute(.markedClauseSegment, value: 2,
                                  range: NSRange(location: NSMaxRange(active), length: tail.utf16.count))
            }
        }
        client.setMarkedText(text, selectionRange: NSRange(location: NSMaxRange(active), length: 0), replacementRange: replacement ?? range)
        replacement = nil
        guard browsing else { popup.hide(); return }
        let start = client.markedRange().location
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: start == NSNotFound ? 0 : start + active.location,
                              lineHeightRectangle: &rect)
        let reading = remaining
        let prefix = String(input.conversionReading.dropLast(reading.count))
        popup.show(choices, index: index, prefix: prefix, reading: String(reading.prefix(length ?? reading.count)),
                   suffix: rest, anchor: rect) { [weak self] i in
            self?.select(i, client)
        }
    }
    private func select(_ i: Int, _ client: IMKTextInput) {
        guard choices.indices.contains(i) else { return }
        if i != index { usage.candidateMoves += 1 }
        editor?.choose(choices[i])
        chosen = true
        index = i
        browsing = false
        showSelection(client)
        if editor == nil && (length == nil || length == remaining.count) { finish(client) }
    }
    private var index = 0
    private var pending: Timer?
    private func cancelPending() {
        pending?.invalidate()
        pending = nil
    }
    private let range = NSRange(location: NSNotFound, length: 0)

    private func mark(_ value: String, _ client: IMKTextInput) {
        if value.isEmpty { usage = Usage() }
        display = value
        client.setMarkedText(value, selectionRange: NSRange(location: input.isAtEndIndex ? value.utf16.count : input.convertTargetBeforeCursor.utf16.count, length: 0), replacementRange: range)
    }
    private func finish(_ client: IMKTextInput, suffix: String = "") {
        cancelPending()
        if let i = suggestionIndex {
            let completion = suggestions[i]
            input = engine.direct(completion.reading)
            display = completion.word
            chosen = false
        }
        if hasInput && !display.isEmpty {
            usage.commits = 1
            if suggestionIndex != nil {
                usage.predictionsShown = 1
                usage.predictionsAccepted = 1
            } else if let firstChoice, segments.isEmpty, length == nil || length == input.conversionReading.count {
                usage.conversions = 1
                usage.firstAccepted = firstChoice == display ? 1 : 0
            }
            if usage.conversions == 1 || usage.predictionsAccepted == 1 {
                record(usage,client,reading:input.conversionReading,word:display)
            } else {
                record(usage,client)
            }
        }
        usage = Usage()
        let value = (choices.isEmpty && display == input.convertTarget ? input.conversionReading : display) + suffix
        let reading = input.conversionReading
        let start = value.isEmpty ? NSNotFound : client.markedRange().location
        if !IsSecureEventInputEnabled(), let editor {
            for change in editor.parts.compactMap(\.correction) {
                do { try Lexicon.shared.learn(change.reading, change.new, replacing:change.old) }
                catch { NSSound.beep() }
            }
        } else if !IsSecureEventInputEnabled(), chosen, segments.isEmpty, length == nil || length == reading.count,
           let firstChoice, firstChoice != display {
            do { try Lexicon.shared.learn(reading, display, replacing:firstChoice) } catch { NSSound.beep() }
        }
        original = nil
        input = ComposingText()
        pendingZ = false
        beforeZ = nil
        display = ""
        resetSelection()
        engine.converter.stopComposition()
        if !value.isEmpty {
            client.insertText(value, replacementRange: range)
            recent = nil
            if start != NSNotFound, !reading.isEmpty, suffix.isEmpty, value.utf16.count <= 256 {
                recent = Commit(text:value, reading:reading, span:NSRange(location:start,length:value.utf16.count))
            }
        }
    }
    override func commitComposition(_ sender: Any!) {
        MainActor.assumeIsolated {
            if let client = sender as? IMKTextInput { finish(client) }
        }
    }
    private static weak var active: Controller?
    private static let recorder = VoiceInput()
    private var session = UUID()
    private var target: IMKTextInput?
    private var belongsToFrontApp: Bool {
        guard let client = target, let front = NSWorkspace.shared.frontmostApplication else { return false }
        return client.bundleIdentifier() == front.bundleIdentifier
    }

    static func startHistory() {
        let history = VoiceHistory.shared
        history.retry = { text in
            guard let owner = active, owner.belongsToFrontApp, let client = owner.target, !owner.hasInput,
                  !IsSecureEventInputEnabled() else { return false }
            return owner.sendVoice(text, draft: VoiceComposition(client))
        }
        VoiceWake.start(fromABC: engine.settings.voiceFromABC != false, history: {
            guard recorder.prepareForHistory() else { return }
            if engine.settings.voiceFromABC == false && InputSourceSetup.currentID() == "com.apple.keylayout.ABC" { return }
            if !history.visible, InputSourceSetup.currentID() == "com.apple.keylayout.ABC",
               let source = InputSourceSetup.sources(enabledOnly:true).first {
                _ = TISSelectInputSource(source)
            }
            history.toggle()
        }, noClient: {
            guard !recorder.listeningForKeys, active?.belongsToFrontApp != true else { return }
            recorder.warnNoTarget(sound: engine.settings.voiceStartSound != false)
        }, modifiers: { flags in
            guard let owner = active, let target = owner.target else { return }
            owner.optionChanged(flags, target)
        })
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.sessionDidResignActiveNotification, object:nil, queue:.main) { _ in
            MainActor.assumeIsolated {
                recorder.cancel()
                VoiceHistory.shared.clear()
                VoiceHistory.shared.close()
            }
        }
    }

    private func sendVoice(_ text: String, draft: VoiceComposition) -> Bool {
        guard !hasInput, !IsSecureEventInputEnabled() else { return false }
        recent = nil
        // History retries must check the destination again, including a different terminal.
        guard VoiceText.canInsert(text, terminal: VoiceText.isTerminal(target?.bundleIdentifier())),
              draft.commit(text) else { return false }
        let token = session
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.25) { [weak self] in
            guard let self, self.session == token, Self.active === self,
                  self.belongsToFrontApp, !self.hasInput, !Self.recorder.listeningForKeys,
                  !VoiceHistory.shared.visible, !IsSecureEventInputEnabled(), draft.unchanged else { return }
            VoiceHistory.shared.unconfirmed(text)
        }
        return true
    }

    private var gesture = OptionGesture()

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        MainActor.assumeIsolated {
            guard #available(macOS 26, *), engine.settings.voice != "off",
                  let target = (sender as? IMKTextInput) ?? self.client() else { return }
            Self.active = self
            self.target = target
            session = UUID()
            gesture = OptionGesture()
            if VoiceWake.consume() {
                optionChanged(.option, target, alreadyHeld: true)
            } else {
                _ = gesture.update(VoiceInput.modifiers, keyDown: true)
            }
        }
    }

    private func optionChanged(_ flags: NSEvent.ModifierFlags, _ client: IMKTextInput, alreadyHeld: Bool = false) {
        guard #available(macOS 26, *), engine.settings.voice != "off",
              let action = gesture.update(flags) else { return }
        switch action {
        case .cancel: if !Self.recorder.finalizing { Self.recorder.cancel() }
        case .release: Self.recorder.release()
        case .press:
            guard !hasInput, !IsSecureEventInputEnabled() else { return }
            Self.beginRecording(self, client: client, alreadyHeld:alreadyHeld)
        }
    }

    private static func beginRecording(_ owner: Controller, client: IMKTextInput, alreadyHeld: Bool) {
        var draft: VoiceComposition?
        guard !recorder.listeningForKeys, !IsSecureEventInputEnabled() else { return }
        guard let app = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let terminal = VoiceText.isTerminal(client.bundleIdentifier())
        let token = owner.session
        recorder.press(alreadyHeld: alreadyHeld, hasTarget: { [weak owner] in
            guard let owner, active === owner, owner.belongsToFrontApp else { return false }
            let candidate = VoiceComposition(client, inline: !terminal && engine.settings.voiceInlinePreview == true)
            guard candidate.hasTarget else { return false }
            draft = candidate
            return true
        },
                       startSound: engine.settings.voiceStartSound != false, classic: engine.settings.voice == "dictation",
                       livePreview: engine.settings.voicePreview != false,
                       fastPreview: engine.settings.voiceFastPreview != false, dictionary: {
            if VoiceHistory.shared.visible { VoiceHistory.shared.close() }
            let words = engine.settings.voiceDictionary == false ? [:] : (try? Lexicon.shared.load().words) ?? [:]
            return VoiceText(words: words, questionMark: engine.settings.punctuation["?"] ?? "?")
        }, valid: { [weak owner] in
            !IsSecureEventInputEnabled() && app == NSWorkspace.shared.frontmostApplication?.processIdentifier &&
            owner?.session == token && owner?.hasInput == false && (draft?.isCurrentSelection ?? true)
        }, accept: { VoiceText.canInsert($0, terminal: terminal) }, preview: { partial in
            if draft?.hasTarget == true { draft?.preview(partial) }
        }, discard: { draft?.discard() }, insert: { [weak owner] text in
            guard let owner, active === owner, owner.belongsToFrontApp, let draft else { return false }
            return owner.sendVoice(text, draft:draft)
        })
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
    }
    override func deactivateServer(_ sender: Any!) {
        MainActor.assumeIsolated {
            cancelPending()
            popup.hide()
            if Self.active === self {
                Self.active = nil
                Self.recorder.release()
            }
            session = UUID()
            target = nil
            recent = nil
            lastKana = nil
        }
        commitComposition(sender)
        super.deactivateServer(sender)
    }
    private func convert(_ client: IMKTextInput, step: Int) {
        if step != 0 && (!choices.isEmpty || step < 0) { usage.candidateMoves += 1 }
        if choices.isEmpty {
            let target = length.map { engine.direct(String(remaining.prefix($0))) } ?? input
            choices = engine.candidates(target) { self.candidateData = $0 }
            firstChoice = choices.first
            chosen = step < 0
            index = step < 0 ? choices.count - 1 : 0
        } else {
            chosen = step != 0
            index = (index + step + choices.count) % choices.count
            if step != 0 { editor?.choose(choices[index]) }
        }
        if !choices.isEmpty { showSelection(client) }
    }
    private func text(_ span: NSRange, _ client: IMKTextInput) -> String? {
        var actual = NSRange(location: NSNotFound, length: 0)
        guard span.location != NSNotFound, (1...256).contains(span.length),
              let result = client.string(from: span, actualRange: &actual), actual == span, result.utf16.count == span.length else { return nil }
        return result
    }

    private func reopen(_ client: IMKTextInput, undo: Bool) -> Bool {
        let selection = client.selectedRange()
        let span: NSRange
        let reading: String
        let word: String
        if undo {
            guard let last = recent, selection.length == 0, selection.location == NSMaxRange(last.span),
                  text(last.span,client) == last.text else { return false }
            span = last.span
            reading = last.reading
            word = last.text
        } else {
            guard let selected = text(selection,client),
                  let kana = (recent?.text == selected ? recent?.reading : nil) ?? Lexicon.shared.reading(for:selected)
            else { return false }
            span = selection
            reading = kana
            word = selected
        }
        guard !reading.isEmpty else { return false }
        recent = nil
        if undo { record(Usage(undos:1),client,reading:reading,word:word) }
        else { record(Usage(reconversions:1),client) }
        original = word
        input = engine.direct(reading)
        if undo {
            display = reading
            client.setMarkedText(reading, selectionRange:NSRange(location:reading.utf16.count,length:0), replacementRange:span)
        } else {
            choices = engine.candidates(input) { self.candidateData = $0 }
            if !choices.contains(word) { choices.append(word) }
            firstChoice = choices.first
            index = choices.firstIndex(of:word) ?? 0
            browsing = true
            replacement = span
            showSelection(client)
        }
        return true
    }

    // At most one management window and one quick-registration window,
    // independently. Helpers still exit when closed and are not the server.
    private static var dictionaryHelpers: [Bool: Process] = [:]

    private func dictionary(_ client: IMKTextInput, manage: Bool) {
        if let current = Self.dictionaryHelpers[manage], current.isRunning {
            _ = NSRunningApplication(processIdentifier: current.processIdentifier)?.activate(options: [.activateIgnoringOtherApps])
            return
        }
        cancelPending()
        var reading = ""
        var word = ""
        var anchor = NSRect.zero
        if !manage {
            let selection = client.selectedRange()
            if selection.location != NSNotFound {
                _ = client.attributes(forCharacterIndex:selection.location, lineHeightRectangle:&anchor)
            }
            if hasInput { reading = String(remaining.prefix(length ?? remaining.count)) }
            else if let selected = text(selection,client) {
                word = selected
                reading = (recent?.text == selected ? recent?.reading : nil) ?? Lexicon.shared.reading(for:selected) ?? ""
            }
        }
        if hasInput {
            chosen = false
            if !manage { editor = nil }
            if !manage { display = original ?? input.conversionReading }
            finish(client)
        }
        // A separate editor process can use this IME without blocking its server.
        let task = Process()
        task.executableURL = Bundle.main.executableURL
        task.arguments = ["--dictionary"]
        let pipe = Pipe()
        task.standardInput = pipe
        task.terminationHandler = { process in
            DispatchQueue.main.async {
                if Self.dictionaryHelpers[manage] === process { Self.dictionaryHelpers[manage] = nil }
            }
        }
        defer { try? pipe.fileHandleForWriting.close() }
        do {
            let request = DictionaryRequest(quick: !manage, reading: String(reading.prefix(128)), word:word, anchor:anchor)
            let data = try JSONEncoder().encode(request)
            try task.run()
            Self.dictionaryHelpers[manage] = task
            try pipe.fileHandleForWriting.write(contentsOf:data)
        } catch { NSSound.beep() }
    }

    // InputMethodKit asks for this menu whenever the system input menu draws.
    // That makes external Login Items changes visible without a cached toggle.
    override func menu() -> NSMenu! {
        MainActor.assumeIsolated {
            let current = LaunchAtLogin.presentation
            let menu = NSMenu()
            menu.autoenablesItems = false
            if #available(macOS 26, *), engine.settings.voice != "off" {
                let history = NSMenuItem(title: "Voice History…", action: #selector(toggleVoiceHistory(_:)), keyEquivalent: "")
                history.target = self
                menu.addItem(history)
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let action: Selector?
            switch current.action {
            case .enable: action = #selector(enableLaunchAtLogin(_:))
            case .disable: action = #selector(disableLaunchAtLogin(_:))
            case nil: action = nil
            }
            let item = NSMenuItem(title: current.title, action: action, keyEquivalent: "")
            item.target = self
            item.state = current.checkmark
            item.isEnabled = action != nil
            menu.addItem(item)
            if current.showSettings {
                let settings = NSMenuItem(title: "Open Login Items Settings…",
                                          action: #selector(openLoginItemSettings(_:)), keyEquivalent: "")
                settings.target = self
                menu.addItem(settings)
            }
            return menu
        }
    }

    // InputMethodKit's command dictionary is not an NSMenuItem. Use explicit
    // actions and check the latest OS status again when the command arrives.
    @objc private func enableLaunchAtLogin(_ sender: Any?) {
        DispatchQueue.main.async { LaunchAtLogin.set(.enable) }
    }

    @objc private func disableLaunchAtLogin(_ sender: Any?) {
        DispatchQueue.main.async { LaunchAtLogin.set(.disable) }
    }

    @objc private func openLoginItemSettings(_ sender: Any?) {
        DispatchQueue.main.async { LaunchAtLogin.openSettings() }
    }

    @objc private func toggleVoiceHistory(_ sender: Any?) {
        DispatchQueue.main.async {
            guard !IsSecureEventInputEnabled(), !Self.recorder.listeningForKeys else { return }
            VoiceHistory.shared.toggle()
        }
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        MainActor.assumeIsolated { process(event, sender) }
    }
    private func process(_ event: NSEvent, _ sender: Any?) -> Bool {
        guard let client = sender as? IMKTextInput else { return false }
        if event.type == .flagsChanged {
            optionChanged(event.modifierFlags, client)
            return false
        }
        guard event.type == .keyDown else { return false }
        _ = gesture.update(event.modifierFlags, keyDown: true)
        if VoiceHistory.shared.handle(event) { return true }
        if Self.recorder.finalizing && event.keyCode != 53 {
            // A keystroke after release invalidates the destination, not the transcript.
            session = UUID()
        } else if Self.recorder.cancel() && event.keyCode == 53 { return true }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let shortcut = event.charactersIgnoringModifiers?.lowercased()
        if hasInput, navigatePredictions(event,client,modifiers,shortcut) { return true }
        if modifiers == [.control,.shift], shortcut == "r" || shortcut == "d" {
            if !event.isARepeat { dictionary(client, manage:shortcut == "d") }
            return true
        }
        if !hasInput, modifiers == .control, event.keyCode == 44 {
            return reopen(client, undo:true)
        }
        if !hasInput, modifiers.isEmpty, event.keyCode == 104 {
            if let lastKana, event.timestamp - lastKana < 0.55 {
                self.lastKana = nil
                _ = reopen(client, undo:false)
            } else { lastKana = event.timestamp }
            return true
        }
        lastKana = nil
        if !hasInput, modifiers == [.control,.shift], shortcut == "j" {
            return reopen(client, undo:false)
        }
        if !hasInput { recent = nil }
        if event.keyCode == 102 {
            finish(client)
            DispatchQueue.main.async {
                if let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
                    TISSelectInputSource(layout)
                }
            }
            return true
        }
        if modifiers.isEmpty, browsing, let key = event.characters, let digit = Int(key),
           (1...CandidatePanel.pageSize).contains(digit) {
            select(index / CandidatePanel.pageSize * CandidatePanel.pageSize + digit - 1, client)
            return true
        }
        let letter = event.charactersIgnoringModifiers?.lowercased()
        if hasInput, modifiers == .control, let letter {
            cancelPending()
            if ["a","b","f","e"].contains(letter), navigateClause(letter, client) { return true }
            if editor != nil && (letter == "i" || letter == "o") {
                editor?.resize(by: letter == "i" ? -1 : 1) { kana in
                    engine.candidates(engine.direct(kana)).first ?? kana
                }
                usage.segmentEdits += 1
                showClause(client)
                return true
            }
            switch letter {
            case "n", "p":
                browsing = true
                convert(client, step: letter == "n" ? 1 : -1)
                return true
            case "j", "m":
                finish(client)
                return true
            case "g", "[":
                cancel(client)
                return true
            case "f", "b":
                if length != nil { return moveSegment(letter == "f", client) }
                return edit(letter, client)
            case "a", "e", "d", "h":
                return edit(letter, client)
            case "i", "o", "k":
                let reading = remaining
                guard !reading.isEmpty else { return true }
                browsing = letter != "k"
                if letter == "k" {
                    chosen = false
                    if editor == nil { firstChoice = nil }
                    let part = String(reading.prefix(length ?? reading.count))
                    choices = [part.applyingTransform(.hiraganaToKatakana, reverse: false) ?? part, part]
                    index = 0
                    editor?.choose(choices[index])
                    showSelection(client)
                } else {
                    usage.segmentEdits += 1
                    length = min(reading.count, max(1, (length ?? reading.count) + (letter == "i" ? -1 : 1)))
                    choices = []
                    convert(client, step: 0)
                }
                return true
            default: break
            }
        }
        if hasInput, modifiers.isEmpty, event.keyCode == 124 || event.keyCode == 123 {
            let forward = event.keyCode == 124
            if navigateClause(forward ? "f" : "b", client) { return true }
            if length != nil { return moveSegment(forward, client) }
            return edit(forward ? "f" : "b", client)
        }
        return processKey(event, client)
    }

    private func navigateClause(_ key: String, _ client: IMKTextInput) -> Bool {
        if editor == nil {
            guard length == nil, !choices.isEmpty,
                  let candidate = candidateData.first(where: { $0.text == display }) else { return false }
            let reading = input.conversionReading
            let parts = ClauseEditor.split(candidate, reading: reading)
            guard let session = ClauseEditor(parts: parts, reading: reading, text: display) else { return false }
            savedConversion = (choices, index, browsing, chosen)
            editor = session
        }
        editor?.move(key)
        showClause(client)
        return true
    }

    private func showClause(_ client: IMKTextInput) {
        guard let part = editor?.current else { return }
        length = part.reading.count
        let alternatives = engine.candidates(engine.direct(part.reading))
        choices = [part.initial]
        if let editor {
            let head = editor.head, tail = editor.tail
            for candidate in candidateData where candidate.text.hasPrefix(head) && candidate.text.hasSuffix(tail) {
                let local = String(candidate.text.dropFirst(head.count).dropLast(tail.count))
                if !local.isEmpty && !choices.contains(local) { choices.append(local) }
            }
        }
        if !part.suffix.isEmpty {
            let stem = String(part.reading.dropLast(part.suffix.count))
            for word in engine.candidates(engine.direct(stem)).prefix(8) {
                let value = word + part.suffix
                if !choices.contains(value) { choices.append(value) }
            }
        }
        for value in alternatives where !choices.contains(value) { choices.append(value) }
        if !choices.contains(part.text) { choices.append(part.text) }
        index = choices.firstIndex(of: part.text) ?? 0
        browsing = true
        showSelection(client)
    }

    private func moveSegment(_ forward: Bool, _ client: IMKTextInput) -> Bool {
        guard let count = length, !choices.isEmpty else { return true }
        if forward {
            guard count < remaining.count else { return true }
            segments.append((count, choices[index]))
            length = remaining.count
        } else {
            guard let last = segments.popLast() else { return true }
            length = last.length
        }
        choices = []
        browsing = true
        convert(client, step: 0)
        return true
    }

    private func edit(_ key: String, _ client: IMKTextInput) -> Bool {
        cancelPending()
        resetSelection()
        pendingZ = false
        beforeZ = nil
        let count = input.convertTarget.count
        switch key {
        case "h": input.deleteBackwardFromCursorPosition(count: 1)
        case "d": input.deleteForwardFromCursorPosition(count: 1)
        default:
            let distance = ["a": -count, "e": count, "f": 1, "b": -1][key] ?? 0
            _ = input.moveCursorFromCursorPosition(count: distance)
        }
        mark(input.convertTarget, client)
        return true
    }

    private func cancel(_ client: IMKTextInput) {
        if let saved = savedConversion {
            editor = nil
            savedConversion = nil
            length = nil
            choices = saved.choices
            index = saved.index
            browsing = saved.browsing
            chosen = saved.chosen
            showSelection(client)
            return
        }
        if let original {
            usage = Usage()
            firstChoice = nil
            chosen = false
            display = original
            finish(client)
            return
        }
        if choices.isEmpty {
            input = ComposingText()
            pendingZ = false
        }
        resetSelection()
        mark(input.convertTarget, client)
    }

    private func processKey(_ event: NSEvent, _ client: IMKTextInput) -> Bool {
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if hasInput { finish(client) }
            return false
        }
        cancelPending()
        let key = event.characters ?? ""
        if pendingZ, let symbol = Symbols.prefixed(key) {
            input.deleteBackwardFromCursorPosition(count: 1)
            pendingZ = false
            if input.isAtEndIndex {
                display = beforeZ ?? input.convertTarget
                finish(client, suffix: symbol)
            } else {
                input.insertAtCursorPosition(symbol, inputStyle: .direct)
                resetSelection()
                mark(input.convertTarget, client)
            }
            return true
        }
        if browsing, key == "x" {
            convert(client, step: -1)
            return true
        }
        if let symbol = engine.settings.punctuation[key] ?? Symbols.normal[key] {
            if !input.isAtEndIndex && choices.isEmpty && input.input.count < 512 {
                input.insertAtCursorPosition(symbol, inputStyle: .direct)
                mark(input.convertTarget, client)
            } else {
                finish(client, suffix: symbol)
            }
            return true
        }
        switch event.keyCode {
        case 36, 76:
            guard hasInput else { return false }
            finish(client)
            return true
        case 125 where hasInput, 126 where hasInput:
            browsing = true
            convert(client, step: event.keyCode == 126 ? -1 : 1)
            return true
        case 49 where hasInput:
            if browsing, !choices.isEmpty, index == choices.count - 1, !event.modifierFlags.contains(.shift) {
                dictionary(client, manage:false)
                return true
            }
            browsing = true
            convert(client, step: event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        case 53 where hasInput:
            cancel(client)
            return true
        case 51 where hasInput:
            return edit("h", client)
        case 117 where hasInput:
            return edit("d", client)
        default:
            guard key.count == 1, "abcdefghijklmnopqrstuvwxyz-'".contains(key) else {
                if hasInput { finish(client) }
                return false
            }
            // A pathological held key must not build an arbitrarily long
            // uncommitted lattice. Commit the previous span before continuing.
            if input.input.count >= 512 { finish(client) }
            beforeZ = key == "z" && input.isAtEndIndex ? display : nil
            input.insertAtCursorPosition(key == "-" ? "ー" : key, inputStyle: .roman2kana)
            pendingZ = key == "z" && input.convertTargetBeforeCursor.last == "z"
        }
        resetSelection()
        let kana = input.convertTarget
        mark(pendingZ ? beforeZ.map { $0 + "z" } ?? kana : kana, client)
        if hasInput, input.isAtEndIndex, kana != "n", input.conversionReading.last?.isASCII == false {
            let delay = TimeInterval(engine.settings.delay < 0 ? 350 : engine.settings.delay) / 1000
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self, weak client] timer in
                MainActor.assumeIsolated {
                    guard let self, self.pending === timer else { return }
                    self.pending = nil
                    guard let client, self.hasInput, !self.browsing, self.original == nil else { return }
                    if engine.settings.delay >= 0 { self.convert(client, step: 0) }
                    self.suggest(client)
                }
            }
            pending = timer
            RunLoop.main.add(timer, forMode: .default)
        }
        return true
    }
}

MainActor.assumeIsolated {
if let mode = CommandLine.arguments.dropFirst().first, ["--setup", "--register-input-source", "--check-input-source"].contains(mode) {
    exit(InputSourceSetup.run(mode:mode))
} else if CommandLine.arguments.dropFirst().first == "--mcp" {
    IMEMCP(store:.shared, stats:.shared) { reading,personal in
        defer { engine.converter.stopComposition() }
        return engine.candidates(engine.direct(reading),personal:personal)
    }.run()
} else if CommandLine.arguments.dropFirst().first == "--predict" {
    for raw in CommandLine.arguments.dropFirst(2) {
        print(raw, engine.predictions(engine.compose(raw)).map { "\($0.reading)→\($0.word)" })
    }
} else if CommandLine.arguments.dropFirst().first == "--convert" {
    for raw in CommandLine.arguments.dropFirst(2) {
        let input = engine.compose(raw)
        print(input.conversionReading, engine.candidates(input).prefix(5))
        engine.converter.stopComposition()
    }
} else if CommandLine.arguments.dropFirst().first == "--dictionary" {
    DictionaryApp().run()
} else {
    let serverLock: ServerRunLock
    do {
        let directory = URL.homeDirectory.appending(path: "Library/Application Support/Imemodoki")
        guard let acquired = try ServerRunLock.acquire(in: directory) else { exit(0) }
        serverLock = acquired
    } catch {
        FileHandle.standardError.write(Data("Imemodoki: could not acquire server lock.\n".utf8))
        exit(1)
    }
    Analytics.queue.async {
        if FileManager.default.fileExists(atPath:Analytics.shared.url.path),
           let state = try? Lexicon.shared.load() {
            try? Analytics.shared.prune(state.agent ?? AgentSettings())
        }
    }
    let app = NSApplication.shared
    guard let server = IMKServer(name: Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
                                 bundleIdentifier: Bundle.main.bundleIdentifier!) else {
        FileHandle.standardError.write(Data("Imemodoki: could not start input method server.\n".utf8))
        exit(1)
    }
    if #available(macOS 26, *) {
        let settings = Settings.load()
        if settings.voice != "off" { Controller.startHistory() }
    }
    withExtendedLifetime((server, serverLock)) { app.run() }
}
}
