import SwiftUI

struct AgentView: View {
    let store: Lexicon
    let stats: Analytics
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var cfg = AgentSettings()
    @State private var excluded = ""
    @State private var list: [Proposal] = []
    @State private var filter = "pending"
    @State private var error = ""
    @State private var clear = false
    @State private var days = 7
    @State private var summary: [String:Any] = [:]
    @State private var ranking: [[String:Any]] = []

    var body: some View {
        VStack(spacing:14) {
            HStack {
                Label("AI・統計",systemImage:"chart.bar.xaxis").font(.title2.bold())
                Spacer()
                Button("更新",systemImage:"arrow.clockwise") { reload() }
            }
            Picker("表示",selection:$tab) {
                Text("統計").tag(0)
                Text("AI提案  \(list.filter { $0.status == "pending" }.count)").tag(1)
                Text("設定と権限").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            Group {
                if tab == 0 { dashboard }
                else if tab == 1 { proposals }
                else { settings }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            HStack {
                Text(error.isEmpty ? "このMacで集計・保存" : error)
                    .foregroundStyle(error.isEmpty ? Color.secondary : Color.red).font(.callout)
                Spacer()
                Button("完了") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(width:534,height:490).padding(20)
        .onAppear { reload() }
        .onChange(of:days) { _,_ in reload() }
        .alert("統計をすべて削除しますか？",isPresented:$clear) {
            Button("削除",role:.destructive) { perform { try stats.clear() } }
            Button("キャンセル",role:.cancel) {}
        } message: { Text("辞書と学習データ、AI提案は残ります。統計は元に戻せません。") }
    }

    func metric(_ title:String,_ key:String,rate:Bool = false) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(.secondary).font(.callout)
            if rate {
                Text((summary[key] as? Double)?.formatted(.percent.precision(.fractionLength(1))) ?? "—")
            } else { Text(String(summary[key] as? Int ?? 0)) }
        }.font(.title2.monospacedDigit()).frame(maxWidth:.infinity,alignment:.leading)
            .padding(12).background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:10))
    }
    var dashboard: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(cfg.collect ? "集計中" : "集計オフ",systemImage:cfg.collect ? "circle.fill" : "pause.circle")
                    .foregroundStyle(cfg.collect ? Color.green : .secondary)
                Spacer()
                Picker("期間",selection:$days) {
                    ForEach([1,7,30,90],id:\.self) { Text("直近\($0)日").tag($0) }
                }.frame(width:150)
            }
            HStack { metric("確定","commits"); metric("第一候補採用率","firstRate",rate:true); metric("予測採用率","predictionRate",rate:true) }
            HStack { metric("候補移動","candidateMoves"); metric("文節調整","segmentEdits"); metric("確定取り消し","undos") }
            Divider()
            Text("追加操作の多い読み").font(.headline)
            if ranking.isEmpty {
                Text(cfg.terms ? "対象の集計データがありません。" : "読み別の集計はオフです。").foregroundStyle(.secondary)
                Button("設定と権限を開く") { tab = 2 }
            } else {
                ScrollView {
                    ForEach(ranking.indices,id:\.self) { i in
                        HStack {
                            Text(ranking[i]["reading"] as? String ?? "")
                            Spacer()
                            Text("\(ranking[i]["extraActions"] as? Int ?? 0) 回").monospacedDigit()
                        }.padding(.vertical,3)
                    }
                }
            }
            Spacer()
            Text("追加操作は候補移動・文節調整・確定取り消し・再変換の合計です。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    var proposals: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("表示",selection:$filter) {
                Text("確認待ち").tag("pending"); Text("承認済み").tag("approved"); Text("却下済み").tag("rejected")
            }.pickerStyle(.segmented).labelsHidden()
            Text("承認した語は既存の登録語の後に追加します。出典はAIの申告です。")
                .font(.callout).foregroundStyle(.secondary)
            let items = list.filter { $0.status == filter }
            if items.isEmpty {
                ContentUnavailableView("該当する提案はありません",systemImage:"tray")
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach(items) { p in
                            HStack {
                                VStack(alignment:.leading,spacing:3) {
                                    Text(p.word).font(.headline).textSelection(.enabled)
                                    Text(p.reading + "  ·  " + p.source).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if filter == "pending" {
                                    Button("却下") { review(p,"reject") }
                                    Button("承認") { review(p,"approve") }.buttonStyle(.borderedProminent)
                                } else if filter == "approved" {
                                    Button("登録を取り消す") { review(p,"undo") }
                                } else {
                                    Button("再提案を許可") { review(p,"forget") }
                                }
                            }.padding(.vertical,5)
                            Divider()
                        }
                    }
                }
            }
        }
    }
    func binding<T>(_ path:WritableKeyPath<AgentSettings,T>) -> Binding<T> {
        Binding(get:{cfg[keyPath:path]}, set:{ value in
            perform {
                try store.update { s in
                    var settings = s.agent ?? AgentSettings()
                    settings[keyPath:path] = value
                    s.agent = settings
                }
            }
        })
    }
    var settings: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Toggle("統計を集計",isOn:binding(\.collect))
                    Spacer()
                    Picker("保持期間",selection:binding(\.keepDays)) {
                        ForEach([7,14,30,60,90],id:\.self) { Text("\($0)日").tag($0) }
                    }.frame(width:150)
                }
                Toggle("読みと確定した短い単語を集計",isOn:binding(\.terms))
                Toggle("アプリ別に集計（Bundle ID）",isOn:binding(\.apps))
                HStack {
                    TextField("除外するBundle IDをカンマ区切りで入力",text:$excluded).textFieldStyle(.roundedBorder)
                    Button("適用") {
                        binding(\.excluded).wrappedValue = excluded.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
                    }
                }
                Text("除外は今後の統計のみ対象。保持期間を短くすると期間外の統計が削除されます。")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Label("MCPからのアクセス",systemImage:"lock").font(.headline)
                Toggle("集計結果を公開",isOn:binding(\.share))
                Text("オンにすると、有効な内訳（読み・単語やアプリ名）も接続先AIが取得できます。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("個人辞書・学習・固定候補の参照を許可",isOn:binding(\.dictionary))
                Toggle("AIから単語の提案を受け付ける（承認制）",isOn:binding(\.proposals))
                Divider()
                Button("統計を全削除…",role:.destructive) { clear = true }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
        }
    }
    func review(_ proposal:Proposal,_ action:String) {
        perform { try store.review(proposal,action:action) }
    }
    func perform(_ change:() throws -> Void) {
        do { try change(); reload() }
        catch { self.error = "更新できません。再読み込みしてお試しください。" }
    }
    func reload() {
        do {
            let state = try store.load()
            cfg = state.agent ?? AgentSettings()
            excluded = cfg.excluded.joined(separator:", ")
            list = (state.suggestions ?? []).reversed()
            summary = try stats.report(group:"summary",days:days,offset:0,limit:1,settings:cfg).first ?? [:]
            ranking = cfg.terms ? try stats.report(group:"stress",days:days,offset:0,limit:20,settings:cfg).filter { ($0["extraActions"] as? Int ?? 0) > 0 } : []
            error = ""
        } catch { self.error = "設定または統計を読み込めません。" }
    }
}
