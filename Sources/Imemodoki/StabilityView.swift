import SwiftUI

struct StabilityView: View {
    let store: Lexicon
    @Environment(\.dismiss) private var dismiss
    @State private var rule = CandidateStability()
    @State private var learning = true
    @State private var search = ""
    @State private var error = ""
    private var readings: [String] {
        rule.pairs.filter { key, pair in
            search.isEmpty || [key,pair.original,pair.alternate].contains { $0.localizedCaseInsensitiveContains(search) }
        }.keys.sorted { a,b in
            if rule.pairs[a]?.locked != rule.pairs[b]?.locked { return rule.pairs[a]?.locked == true }
            return a < b
        }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:14) {
            HStack {
                Label("第一候補の入れ替わり防止",systemImage:"pin.fill").font(.title2.bold())
                Spacer()
                Toggle("有効",isOn:Binding(get:{ rule.enabled }, set:{ value in
                    update { $0.enabled = value }
                })).toggleStyle(.switch)
            }
            GroupBox {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Picker("判定期間",selection:Binding(get:{rule.days},set:{ value in
                            update { $0.days = value; $0.prune(at:Date().timeIntervalSince1970) }
                        })) {
                            ForEach([1,3,7,14,30],id:\.self) { Text("\($0)日").tag($0) }
                        }.frame(width:156)
                        Spacer()
                        Stepper("固定まで  \(rule.trips) 往復",value:Binding(get:{rule.trips},set:{ value in
                            update { $0.trips = value }
                        }),in:1...5)
                    }.disabled(!rule.enabled || !learning)
                    Text("「変換 → 返還 → 変換」の確定で1往復。固定後も別の候補を選べます。")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(8)
            }
            if !learning || !rule.enabled {
                Text(!learning ? "候補の学習がオフのため、固定も休止中です。" :
                     "固定は休止中です。別の候補を学習した読みは固定が解除されます。")
                    .foregroundStyle(.secondary)
            }
            HStack {
                TextField("読み・候補で検索",text:$search).textFieldStyle(.roundedBorder)
                Text("固定 \(rule.pairs.values.filter(\.locked).count) 件").foregroundStyle(.secondary)
            }
            if readings.isEmpty {
                VStack(spacing:8) {
                    Image(systemName:"arrow.left.arrow.right").font(.title2)
                    Text(search.isEmpty ? "まだ候補の入れ替わりはありません" : "該当する読みはありません")
                }.foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(readings,id:\.self) { key in
                            if let pair = rule.pairs[key] {
                                HStack {
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(key).font(.caption).foregroundStyle(.secondary)
                                        Text("① \(pair.original)　② \(pair.alternate)").lineLimit(1)
                                            .help("\(pair.original) / \(pair.alternate)")
                                    }
                                    Spacer()
                                    if pair.locked {
                                        Label("固定",systemImage:"pin.fill").foregroundStyle(Color.accentColor)
                                        Button("入れ替え") {
                                            update { state in
                                                guard var current = state.pairs[key], current.locked else { return }
                                                (current.original,current.alternate) = (current.alternate,current.original)
                                                state.pairs[key] = current
                                            }
                                        }.disabled(!rule.enabled || !learning)
                                    } else {
                                        Text("判定中 · \(pair.changes / 2) 往復").foregroundStyle(.secondary)
                                    }
                                    Button(pair.locked ? "解除" : "リセット") { update { $0.pairs[key] = nil } }
                                }.padding(.vertical,9)
                                Divider()
                            }
                        }
                    }.padding(.horizontal,6)
                }
            }
            HStack {
                Text(error.isEmpty ? "解除すると、その読みの通常の学習に戻ります。" : error)
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("完了") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:554,height:458)
        .onAppear { reload() }
    }

    private func reload() {
        do {
            let data = try store.load()
            rule = data.stability ?? CandidateStability()
            rule.prune(at:Date().timeIntervalSince1970)
            learning = data.learning ?? true
            error = ""
        } catch { self.error = "設定を読み込めませんでした" }
    }
    private func update(_ change: (inout CandidateStability) -> Void) {
        do {
            try store.update { $0.changeStability(change) }
            reload()
        } catch { self.error = "保存できませんでした。もう一度お試しください。" }
    }
}
