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
                Label("マイ辞書", systemImage: "character.book.closed.ja").font(.title2.bold())
                Spacer()
                Toggle("予測変換", isOn: Binding(get: { prediction }, set: { value in
                    perform { try store.update { $0.prediction = value } }
                })).toggleStyle(.switch)
                Toggle("選んだ候補を学習", isOn: Binding(get: { learning }, set: { value in
                    perform { try store.update { $0.learning = value } }
                })).toggleStyle(.switch)
            }
            GroupBox {
                VStack(alignment:.leading, spacing:10) {
                    Text(selected == nil ? "単語登録" : "登録内容を編集").font(.headline)
                    HStack {
                        TextField("読み（ひらがな）", text:$reading).focused($focus,equals:1)
                        TextField("単語・定型文", text:$word).focused($focus,equals:2)
                    }.textFieldStyle(.roundedBorder)
                    HStack {
                        Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button("新規") { reset() }
                        Button(selected == nil ? "登録" : "保存") { save() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(reading.isEmpty || word.isEmpty)
                    }
                }.padding(10)
            }
            HStack {
                TextField("読み・単語で検索", text:$search).textFieldStyle(.roundedBorder)
                Text("\(filtered.count) 件").foregroundStyle(.secondary)
            }
            Table(filtered, selection:$selected) {
                TableColumn("読み", value: \.reading)
                TableColumn("単語", value: \.word)
                TableColumn("種類") { row in Text(row.learned ? "学習" : "登録").foregroundStyle(.secondary) }.width(60)
                TableColumn("") { row in
                    Button { deleting = row } label: {
                        Label("削除", systemImage: "trash").foregroundStyle(.red)
                    }.buttonStyle(.borderless).help("「\(row.word)」を削除")
                }.width(64)
            }
            .onDeleteCommand { deleting = selected }
            .onChange(of:selected) { _, row in
                if let row { reading = row.reading; word = row.word; message = row.learned ? "保存すると登録語になります" : "" }
            }
            HStack {
                Button { showAgent = true } label: { Label("AI・統計…",systemImage:"chart.bar") }
                Button { showStability = true } label: { Label("第一候補の入れ替わり防止…",systemImage:"pin") }
                Spacer()
                Button("選択を削除", role:.destructive) { deleting = selected }.disabled(selected == nil)
                Button("閉じる") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(minWidth:540,minHeight:485)
        .sheet(isPresented:$showAgent, onDismiss:{ perform {} }) { AgentView(store:store,stats:.shared) }
        .sheet(isPresented:$showStability, onDismiss:{ perform {} }) { StabilityView(store:store) }
        .alert(item:$deleting) { row in
            Alert(title:Text("「\(row.word)」を削除しますか？"),
                  message:Text("読み　\(row.reading)\n" + (row.learned ? "学習した優先順位を削除します。" : "個人辞書から削除します。")),
                  primaryButton:.destructive(Text("削除")) {
                    perform {
                        try store.save(nil, replacing:row)
                        if selected == row { reset() }
                        message = "「\(row.word)」を削除しました"
                    }
                  }, secondaryButton:.cancel(Text("キャンセル")))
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
        } catch { message = "辞書を更新できません。設定ファイルを確認してください。" }
    }
    func save() {
        let r = reading.trimmingCharacters(in:.whitespacesAndNewlines)
        let w = word.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !r.isEmpty, !w.isEmpty, r.count <= 128, w.count <= 512 else { message = "読みは1〜128字、単語は1〜512字です"; return }
        let hira = Lexicon.hiragana(r)
        perform {
            try store.save(Entry(reading:hira,word:w), replacing:selected)
            reset()
            search = ""
            message = "「\(w)」を保存しました"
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
                    Text("単語").fontWeight(.medium)
                    TextField("単語・定型文", text:$word).focused($focus,equals:1)
                }
                GridRow {
                    Text("読み").fontWeight(.medium)
                    TextField("ひらがな", text:$reading).focused($focus,equals:2)
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            HStack {
                Text(error.isEmpty ? "読みを確認して登録" : error)
                    .font(.callout).foregroundStyle(error.isEmpty ? Color.secondary : Color.red)
                Spacer()
                Button("キャンセル", action:close).keyboardShortcut(.cancelAction)
                Button("登録") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(word.isEmpty || reading.isEmpty)
            }
        }.padding(18).frame(width:420,height:158)
        .onAppear { focus = word.isEmpty && !reading.isEmpty ? 1 : 2 }
    }
    private func save() {
        let r = Lexicon.hiragana(reading.trimmingCharacters(in:.whitespacesAndNewlines))
        let w = word.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...128).contains(r.count), (1...512).contains(w.count) else {
            error = "読み1〜128字・単語1〜512字"
            return
        }
        do {
            try store.save(Entry(reading:r,word:w), replacing:nil)
            close()
        } catch { self.error = "保存できませんでした" }
    }
}

@MainActor final class DictionaryApp: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    func run() {
        let request = (try? JSONDecoder().decode(DictionaryRequest.self, from:FileHandle.standardInput.readDataToEndOfFile())) ?? DictionaryRequest()
        let app = NSApplication.shared
        app.setActivationPolicy(request.quick ? .accessory : .regular)
        let menu = NSMenu()
        let edit = NSMenu(title:"編集")
        for (name,action,key) in [("取り消す","undo:","z"),("カット","cut:","x"),("コピー","copy:","c"),("ペースト","paste:","v"),("すべて選択","selectAll:","a")] {
            edit.addItem(withTitle:name, action:NSSelectorFromString(action), keyEquivalent:key)
        }
        let main = NSMenu()
        main.addItem(withTitle:"辞書を閉じる", action:#selector(NSApplication.terminate(_:)),keyEquivalent:"w")
        let root = NSMenuItem(); menu.addItem(root); root.submenu = main
        let item = NSMenuItem(); menu.addItem(item); item.submenu = edit
        app.mainMenu = menu
        let window: NSWindow
        if request.quick {
            let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:420,height:158),
                                styleMask:[.titled,.closable], backing:.buffered, defer:false)
            panel.title = "単語登録"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: QuickRegistration(word:request.word, reading:request.reading,
                store:.shared, close:{ NSApp.terminate(nil) }))
            panel.setContentSize(NSSize(width:420,height:158))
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
            window.title = "Imemodoki  ·  辞書設定"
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
