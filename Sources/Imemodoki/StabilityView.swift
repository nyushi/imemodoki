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
                Text("Candidate Stability").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Enabled",isOn:Binding(get:{ rule.enabled }, set:{ value in
                    update { $0.enabled = value }
                })).toggleStyle(.switch)
            }
            GroupBox {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Picker("Window",selection:Binding(get:{rule.days},set:{ value in
                            update { $0.days = value; $0.prune(at:Date().timeIntervalSince1970) }
                        })) {
                            ForEach([1,3,7,14,30],id:\.self) { Text("\($0) days").tag($0) }
                        }.frame(width:156)
                        Spacer()
                        Stepper("Pin after \(rule.trips) round trips",value:Binding(get:{rule.trips},set:{ value in
                            update { $0.trips = value }
                        }),in:1...5)
                    }.disabled(!rule.enabled || !learning)
                    Text("A → B → A counts as one round trip. Other candidates remain selectable.")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(8)
            }
            if !learning || !rule.enabled {
                Text(!learning ? "Paused while candidate learning is off." :
                     "Paused. Learning another candidate unpins that reading.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                TextField("Search reading or candidate",text:$search).textFieldStyle(.roundedBorder)
                Text("\(rule.pairs.values.filter(\.locked).count) pinned").foregroundStyle(.secondary)
            }
            if readings.isEmpty {
                VStack(spacing:8) {
                    Image(systemName:"arrow.left.arrow.right").font(.title2)
                    Text(search.isEmpty ? "No candidate changes yet" : "No matching readings")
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
                                        Label("Pinned",systemImage:"pin.fill").foregroundStyle(Color.accentColor)
                                        Button("Swap") {
                                            update { state in
                                                guard var current = state.pairs[key], current.locked else { return }
                                                (current.original,current.alternate) = (current.alternate,current.original)
                                                state.pairs[key] = current
                                            }
                                        }.disabled(!rule.enabled || !learning)
                                    } else {
                                        Text("Tracking · \(pair.changes / 2)").foregroundStyle(.secondary)
                                    }
                                    Button(pair.locked ? "Unpin" : "Reset") { update { $0.pairs[key] = nil } }
                                }.padding(.vertical,9)
                                Divider()
                            }
                        }
                    }.padding(.horizontal,6)
                }
            }
            HStack {
                Text(error.isEmpty ? "Unpin to resume normal learning." : error)
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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
        } catch { self.error = "Couldn’t load settings." }
    }
    private func update(_ change: (inout CandidateStability) -> Void) {
        do {
            try store.update { $0.changeStability(change) }
            reload()
        } catch { self.error = "Couldn’t save. Try again." }
    }
}
