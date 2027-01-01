import SwiftUI

struct DictionaryView: View {
    @State var reading: String
    @State var word: String
    @State private var search = ""
    @State private var rows: [Entry] = []
    @State private var selected: Entry?
    @State private var showAgent = false
    @State private var showStability = false
    @State private var learning = true
    @State private var prediction = true
    @State private var message = ""
    @State private var deleting: Entry?
    @FocusState private var focus: Int?
    let store = Lexicon.shared
    var filtered: [Entry] {
        rows.filter { search.isEmpty || $0.word.localizedCaseInsensitiveContains(search) || $0.reading.contains(search) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Dictionary").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Prediction", isOn: Binding(get: { prediction }, set: { value in
                    perform { try store.update { $0.prediction = value } }
                })).toggleStyle(.switch)
                Toggle("Learn Selections", isOn: Binding(get: { learning }, set: { value in
                    perform { try store.update { $0.learning = value } }
                })).toggleStyle(.switch)
            }
            GroupBox {
                VStack(alignment:.leading, spacing:10) {
                    Text(selected == nil ? "New Entry" : "Edit Entry").font(.headline)
                    HStack {
                        TextField("Reading (Hiragana)", text:$reading).focused($focus,equals:1)
                        TextField("Word or phrase", text:$word).focused($focus,equals:2)
                    }.textFieldStyle(.roundedBorder)
                    HStack {
                        Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button("New") { reset() }
                        Button(selected == nil ? "Add" : "Save") { save() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(reading.isEmpty || word.isEmpty)
                    }
                }.padding(4)
            }
            HStack {
                TextField("Search reading or word", text:$search).textFieldStyle(.roundedBorder)
                Text("\(filtered.count) entries").foregroundStyle(.secondary)
            }
            Table(filtered, selection:$selected) {
                TableColumn("Reading", value: \.reading)
                TableColumn("Word", value: \.word)
                TableColumn("Type") { row in Text(row.learned ? "Learned" : "Custom").foregroundStyle(.secondary) }.width(76)
                TableColumn("") { row in
                    Button { deleting = row } label: {
                        Label("Delete", systemImage: "trash").labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }.buttonStyle(.borderless).help("Delete \(row.word)")
                }.width(32)
            }
            .onDeleteCommand { deleting = selected }
            .onChange(of:selected) { _, row in
                if let row { reading = row.reading; word = row.word; message = row.learned ? "Saving makes this a custom entry." : "" }
            }
            HStack {
                Button { showAgent = true } label: { Label("Analytics…",systemImage:"chart.bar") }
                Button { showStability = true } label: { Label("Candidate Stability…",systemImage:"pin") }
                Spacer()
                Button("Delete Selected", role:.destructive) { deleting = selected }.disabled(selected == nil)
                Button("Close") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(minWidth:540,minHeight:485)
        .sheet(isPresented:$showAgent, onDismiss:{ perform {} }) { AgentView(store:store,stats:.shared) }
        .sheet(isPresented:$showStability, onDismiss:{ perform {} }) { StabilityView(store:store) }
        .alert(item:$deleting) { row in
            Alert(title:Text("Delete “\(row.word)”?"),
                  message:Text("Reading: \(row.reading)\n" + (row.learned ? "Removes the learned preference." : "Removes this entry from your dictionary.")),
                  primaryButton:.destructive(Text("Delete")) {
                    perform {
                        try store.save(nil, replacing:row)
                        if selected == row { reset() }
                        message = "Deleted “\(row.word)”"
                    }
                  }, secondaryButton:.cancel(Text("Cancel")))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in perform {} }
        .onAppear { perform {}; focus = reading.isEmpty ? 1 : 2 }
    }
    func reset() { selected = nil; reading = ""; word = ""; message = ""; focus = 1 }
    func perform(_ change: () throws -> Void) {
        do {
            try change()
            let data = try store.load()
            rows = data.entries.sorted { ($0.reading,$0.word) < ($1.reading,$1.word) }
            learning = data.learning ?? true
            prediction = data.prediction ?? true
        } catch { message = "Couldn’t update dictionary. Check the settings file." }
    }
    func save() {
        let r = reading.trimmingCharacters(in:.whitespacesAndNewlines)
        let w = word.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !r.isEmpty, !w.isEmpty, r.count <= 128, w.count <= 512 else { message = "Reading: 1–128 characters. Word: 1–512."; return }
        let hira = Lexicon.hiragana(r)
        perform {
            try store.save(Entry(reading:hira,word:w), replacing:selected)
            reset()
            search = ""
            message = "Saved “\(w)”"
        }
    }
}

struct DictionaryRequest: Codable {
    var quick = false
    var reading = ""
    var word = ""
    var anchor = NSRect.zero
}

struct QuickRegistration: View {
    @State var word: String
    @State var reading: String
    @State private var error = ""
    @FocusState private var focus: Int?
    let store: Lexicon
    let close: () -> Void

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            Grid(alignment:.leading, horizontalSpacing:14, verticalSpacing:10) {
                GridRow {
                    Text("Word").fontWeight(.medium)
                    TextField("Word or phrase", text:$word).focused($focus,equals:1)
                }
                GridRow {
                    Text("Reading").fontWeight(.medium)
                    TextField("Hiragana", text:$reading).focused($focus,equals:2)
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            HStack {
                Text(error.isEmpty ? "Confirm reading before saving." : error)
                    .font(.callout).foregroundStyle(error.isEmpty ? Color.secondary : Color.red)
                Spacer()
                Button("Cancel", action:close).keyboardShortcut(.cancelAction)
                Button("Add") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(word.isEmpty || reading.isEmpty)
            }
        }.padding(18).frame(width:440,height:166)
        .onAppear { focus = word.isEmpty && !reading.isEmpty ? 1 : 2 }
    }
    private func save() {
        let r = Lexicon.hiragana(reading.trimmingCharacters(in:.whitespacesAndNewlines))
        let w = word.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...128).contains(r.count), (1...512).contains(w.count) else {
            error = "Reading: 1–128 characters. Word: 1–512."
            return
        }
        do {
            try store.save(Entry(reading:r,word:w), replacing:nil)
            close()
        } catch { self.error = "Couldn’t save entry." }
    }
}

@MainActor final class DictionaryApp: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    func run() {
        let request = (try? JSONDecoder().decode(DictionaryRequest.self, from:FileHandle.standardInput.readDataToEndOfFile())) ?? DictionaryRequest()
        let app = NSApplication.shared
        app.setActivationPolicy(request.quick ? .accessory : .regular)
        let menu = NSMenu()
        let edit = NSMenu(title:"Edit")
        for (name,action,key) in [("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle:name, action:NSSelectorFromString(action), keyEquivalent:key)
        }
        let main = NSMenu()
        main.addItem(withTitle:"Close Dictionary", action:#selector(NSApplication.terminate(_:)),keyEquivalent:"w")
        let root = NSMenuItem(); menu.addItem(root); root.submenu = main
        let item = NSMenuItem(); menu.addItem(item); item.submenu = edit
        app.mainMenu = menu
        let window: NSWindow
        if request.quick {
            let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:440,height:166),
                                styleMask:[.titled,.closable], backing:.buffered, defer:false)
            panel.title = "New Dictionary Entry"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: QuickRegistration(word:request.word, reading:request.reading,
                store:.shared, close:{ NSApp.terminate(nil) }))
            panel.setContentSize(NSSize(width:440,height:166))
            let rect = request.anchor
            let point = rect == .zero ? NSEvent.mouseLocation : rect.origin
            if let screen = NSScreen.screens.first(where:{ $0.frame.contains(point) }) ?? NSScreen.main {
                let bounds = screen.visibleFrame.insetBy(dx:10,dy:10)
                let x = max(bounds.minX,min(point.x-12,bounds.maxX-panel.frame.width))
                let y = point.y-panel.frame.height-8
                let above = min(bounds.maxY-panel.frame.height,point.y+rect.height+8)
                panel.setFrameOrigin(NSPoint(x:x,y:y < bounds.minY ? max(bounds.minY,above) : y))
            }
            window = panel
        } else {
            let host = NSHostingController(rootView:DictionaryView(reading:"",word:""))
            host.sizingOptions = []
            window = NSWindow(contentViewController:host)
            window.title = "Imemodoki"
            window.contentMinSize = NSSize(width:560,height:490)
            window.setContentSize(NSSize(width:650,height:520))
            window.center()
        }
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps:true)
        withExtendedLifetime((window,self)) { app.run() }
    }
}
