import SwiftUI
import Carbon

struct RecordingLimit {
    static let choices = [1, 2, 3, 5]
    static let defaultMinutes = 3
    let seconds: Int
    init(minutes: Int) {
        seconds = 60 * (Self.choices.contains(minutes) ? minutes : Self.defaultMinutes)
    }
    func warning(at elapsed: Int) -> Bool { elapsed >= seconds - 30 }
    func expired(at elapsed: Int) -> Bool { elapsed >= seconds }
}

struct VoiceLog {
    struct Item: Identifiable {
        let id = UUID()
        let text: String
        let date: Date
    }
    var items: [Item] = []
    mutating func trim(now: Date, limit: Int, minutes: Int) {
        items.removeAll { now.timeIntervalSince($0.date) >= Double(minutes * 60) }
        items = Array(items.prefix(max(0, limit)))
    }
}

private final class HistoryWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c",
           VoiceHistory.shared.handle(event) { return true }
        return super.performKeyEquivalent(with:event)
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, VoiceHistory.shared.handle(event) { return }
        super.sendEvent(event)
    }
}

@MainActor final class VoiceHistory: ObservableObject {
    static let shared = VoiceHistory()
    @Published private(set) var log = VoiceLog()
    @Published var selected: UUID?
    @Published private(set) var notice = ""
    @Published private(set) var temporary: VoiceLog.Item?
    @Published var settings = false
    @Published var enabled = UserDefaults.standard.object(forKey:"voiceHistoryEnabled") as? Bool ?? true
    @Published var limit = min(100, max(1, UserDefaults.standard.object(forKey:"voiceHistoryLimit") as? Int ?? 20))
    @Published var recordingMinutes = UserDefaults.standard.object(forKey:"voiceRecordingMinutes") as? Int ?? RecordingLimit.defaultMinutes
    @Published var minutes = min(360, max(5, UserDefaults.standard.object(forKey:"voiceHistoryMinutes") as? Int ?? 60))
    var retry: ((String) -> Bool)?
    private var expiry: Timer?
    private var window: HistoryWindow?
    var visible: Bool { window?.isVisible == true }
    var entries: [VoiceLog.Item] { temporary.map { [$0] } ?? log.items }
    var current: VoiceLog.Item? { entries.first { $0.id == selected } }

    func saveSettings() {
        let d = UserDefaults.standard
        d.set(recordingMinutes, forKey:"voiceRecordingMinutes")
        d.set(enabled, forKey:"voiceHistoryEnabled")
        d.set(limit, forKey:"voiceHistoryLimit")
        d.set(minutes, forKey:"voiceHistoryMinutes")
        prune()
    }

    private func prune() {
        expiry?.invalidate()
        log.trim(now: Date(), limit: enabled ? limit : 0, minutes: minutes)
        if let temp = temporary, Date().timeIntervalSince(temp.date) >= Double(minutes * 60) { temporary = nil }
        if current == nil { selected = entries.first?.id }
        let dates = [log.items.last?.date, temporary?.date].compactMap { $0 }
        if let oldest = dates.min() {
            let timer = Timer(timeInterval: max(0.1, oldest.timeIntervalSinceNow + Double(minutes * 60)), repeats:false) { [weak self] _ in
                MainActor.assumeIsolated { self?.prune() }
            }
            expiry = timer
            RunLoop.main.add(timer, forMode:.common)
        }
    }

    func deliver(_ text: String, insert: () -> Bool) -> Bool {
        guard !text.isEmpty, !IsSecureEventInputEnabled() else { return false }
        let entry = VoiceLog.Item(text:text, date:Date())
        if enabled { log.items.insert(entry, at:0) }
        prune()
        if insert() { return true }
        if !enabled { temporary = entry }
        selected = entry.id
        notice = "Couldn’t confirm insertion. Select a text field to insert again, or copy."
        open()
        return false
    }

    func recoverPartial(_ text: String, reason: String? = nil) {
        guard !text.isEmpty, !IsSecureEventInputEnabled() else { return }
        _ = deliver(text) { false }
        notice = (reason.map { $0 + " " } ?? "") + "Partial transcript recovered. Check the text before inserting."
    }

    func unconfirmed(_ text: String) {
        let item = log.items.first(where: { $0.text == text }) ?? VoiceLog.Item(text:text,date:Date())
        if !enabled { temporary = item }
        selected = item.id
        notice = "Insertion not confirmed. Check for duplicate text before retrying."
        open()
    }
    func toggle() {
        if visible { close(); return }
        notice = ""
        selected = log.items.first?.id
        open()
    }
    private func open() {
        guard !IsSecureEventInputEnabled() else { return }
        prune()
        settings = false
        if window == nil {
            let w = HistoryWindow(contentRect:NSRect(x:0,y:0,width:520,height:370),
                                  styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
            w.isFloatingPanel = true
            w.level = .popUpMenu
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.setAccessibilityLabel("Voice History")
            let host = NSHostingView(rootView: HistoryView(model:self))
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView(frame:w.contentView!.bounds)
                glass.cornerRadius = 24
                glass.contentView = host
                w.contentView = glass
            } else {
                let effect = NSVisualEffectView(frame:w.contentView!.bounds)
                effect.material = .popover
                effect.blendingMode = .behindWindow
                effect.state = .active
                effect.wantsLayer = true
                effect.layer?.cornerRadius = 16
                effect.layer?.masksToBounds = true
                host.frame = effect.bounds
                host.autoresizingMask = [.width,.height]
                effect.addSubview(host)
                w.contentView = effect
            }
            window = w
        }
        if let frame = NSScreen.main?.visibleFrame {
            window?.setFrameOrigin(NSPoint(x:round(frame.midX - 260), y:frame.minY + min(150, max(0, frame.height - 370))))
        }
        window?.makeKeyAndOrderFront(nil)
    }
    func close() {
        window?.orderOut(nil)
        temporary = nil
        notice = ""
        settings = false
    }
    func copy() {
        guard let item = current else { return }
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(item.text, forType:.string) { close() }
    }
    func insert() {
        guard let item = current, !IsSecureEventInputEnabled() else { return }
        if retry?(item.text) == true { close() }
        else { notice = "Select a text field, then press Return. You can also copy." }
    }
    func remove() {
        guard let id = selected, let index = entries.firstIndex(where:{ $0.id == id }) else { return }
        if temporary != nil { temporary = nil }
        else { log.items.removeAll { $0.id == id } }
        notice = ""
        selected = entries.isEmpty ? nil : entries[min(index, entries.count - 1)].id
        prune()
    }
    func clear() {
        log.items.removeAll()
        temporary = nil
        selected = nil
        notice = ""
        prune()
    }
    func handle(_ event: NSEvent) -> Bool {
        guard visible, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.control,.command,.shift,.option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 { close(); return true }
        if settings { return false }
        if event.isARepeat && [2,36,76].contains(event.keyCode) { return true }
        if flags == .command && key == "c" { copy(); return true }
        if flags == .control && key == "d" { remove(); return true }
        if flags.isEmpty && [36,76].contains(event.keyCode) { insert(); return true }
        let down = (flags == .control && key == "n") || (flags.isEmpty && event.keyCode == 125)
        let up = (flags == .control && key == "p") || (flags.isEmpty && event.keyCode == 126)
        if down || up {
            let i = entries.firstIndex { $0.id == selected } ?? 0
            if !entries.isEmpty { selected = entries[max(0,min(i + (down ? 1 : -1),entries.count - 1))].id }
            return true
        }
        close()
        return false
    }
}

private struct HistoryView: View {
    @ObservedObject var model: VoiceHistory
    @State private var confirm = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(model.settings ? "Voice History Settings" : "Voice History").font(.headline)
                Spacer()
                Button { model.settings.toggle() } label: {
                    Image(systemName:model.settings ? "chevron.backward" : "gearshape")
                }.help(model.settings ? "Back" : "Settings")
                Button { model.close() } label: { Image(systemName:"xmark") }.help("Close (Esc)")
            }.buttonStyle(.borderless)
            if model.settings {
                Picker("Recording limit", selection:$model.recordingMinutes) {
                    ForEach(RecordingLimit.choices,id:\.self) { Text("\($0) min").tag($0) }
                }
                Toggle("Keep Transcripts in Memory",isOn:$model.enabled).toggleStyle(.switch)
                Stepper("Limit: \(model.limit) entries",value:$model.limit,in:1...100)
                Picker("Retention",selection:$model.minutes) {
                    ForEach([5,15,30,60,180,360],id:\.self) { Text("\($0) min").tag($0) }
                }
                Text("Audio is never saved. History clears when the IME quits or retention is disabled.").foregroundStyle(.secondary)
                Spacer()
                Button(confirm ? "Confirm Clear All" : "Clear History…",role:.destructive) {
                    if confirm { model.clear(); confirm = false } else { confirm = true }
                }.disabled(model.entries.isEmpty)
            } else {
                if !model.notice.isEmpty {
                    Label(model.notice,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
                if model.entries.isEmpty {
                    Spacer()
                    Text(model.enabled ? "No transcriptions" : "History is off").foregroundStyle(.secondary).frame(maxWidth:.infinity)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:3) {
                                ForEach(model.entries) { item in
                                    Button { model.selected = item.id } label: {
                                        HStack(alignment:.top) {
                                            Text(item.text).lineLimit(item.id == model.selected ? nil : 1)
                                                .frame(maxWidth:.infinity,alignment:.leading)
                                            Text(item.date,style:.time).font(.caption).foregroundStyle(.secondary)
                                        }.padding(9).contentShape(Rectangle())
                                    }.buttonStyle(.plain).background(item.id == model.selected ? Color.accentColor.opacity(0.18) : .clear,
                                                                    in:RoundedRectangle(cornerRadius:10)).id(item.id)
                                }
                            }
                        }.onChange(of:model.selected) { _,id in if let id { proxy.scrollTo(id) } }
                    }
                }
                HStack {
                    Button("Delete  ⌃D") { model.remove() }
                    Spacer()
                    Button("Copy  ⌘C") { model.copy() }
                    Button("Insert  ↩") { model.insert() }.buttonStyle(.borderedProminent)
                }.disabled(model.current == nil)
            }
        }.padding(20).frame(width:520,height:370)
        .onChange(of:model.enabled) { _,_ in model.saveSettings() }
        .onChange(of:model.limit) { _,_ in model.saveSettings() }
        .onChange(of:model.recordingMinutes) { _,_ in model.saveSettings() }
        .onChange(of:model.minutes) { _,_ in model.saveSettings() }
        .onChange(of:model.settings) { _,_ in confirm = false }
    }
}
