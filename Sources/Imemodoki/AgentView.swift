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
                Text("Analytics").font(.title2.weight(.semibold))
                Spacer()
                Button("Refresh",systemImage:"arrow.clockwise") { reload() }.labelStyle(.iconOnly).help("Refresh")
            }
            Picker("View",selection:$tab) {
                Text("Overview").tag(0)
                Text("Proposals (\(list.filter { $0.status == "pending" }.count))").tag(1)
                Text("Privacy").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            Group {
                if tab == 0 { dashboard }
                else if tab == 1 { proposals }
                else { settings }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            HStack {
                Text(error.isEmpty ? "Stored on this Mac" : error)
                    .foregroundStyle(error.isEmpty ? Color.secondary : Color.red).font(.callout)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(width:534,height:490).padding(20)
        .onAppear { reload() }
        .onChange(of:days) { _,_ in reload() }
        .alert("Delete all statistics?",isPresented:$clear) {
            Button("Delete",role:.destructive) { perform { try stats.clear() } }
            Button("Cancel",role:.cancel) {}
        } message: { Text("This can’t be undone. Dictionary entries, learned preferences and AI proposals will remain.") }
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
                Label(cfg.collect ? "Collecting" : "Collection Off",systemImage:cfg.collect ? "circle.fill" : "pause.circle")
                    .foregroundStyle(cfg.collect ? Color.green : .secondary)
                Spacer()
                Picker("Period",selection:$days) {
                    ForEach([1,7,30,90],id:\.self) { Text("Last \($0) days").tag($0) }
                }.frame(width:168)
            }
            HStack { metric("Commits","commits"); metric("Top Candidate","firstRate",rate:true); metric("Prediction Use","predictionRate",rate:true) }
            HStack { metric("Candidate Moves","candidateMoves"); metric("Segment Edits","segmentEdits"); metric("Undos","undos") }
            Divider()
            Text("Readings with Most Extra Actions").font(.headline)
            if ranking.isEmpty {
                Text(cfg.terms ? "No matching statistics." : "Reading statistics are off.").foregroundStyle(.secondary)
                Button("Privacy Settings") { tab = 2 }
            } else {
                ScrollView {
                    ForEach(ranking.indices,id:\.self) { i in
                        HStack {
                            Text(ranking[i]["reading"] as? String ?? "")
                            Spacer()
                            Text("\(ranking[i]["extraActions"] as? Int ?? 0)").monospacedDigit()
                        }.padding(.vertical,3)
                    }
                }
            }
            Spacer()
            Text("Extra actions: candidate moves, segment edits, undos and reconversions.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    var proposals: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("View",selection:$filter) {
                Text("Pending").tag("pending"); Text("Approved").tag("approved"); Text("Rejected").tag("rejected")
            }.pickerStyle(.segmented).labelsHidden()
            Text("Approved words are added after existing custom entries. Sources are reported by AI.")
                .font(.callout).foregroundStyle(.secondary)
            let items = list.filter { $0.status == filter }
            if items.isEmpty {
                ContentUnavailableView("No Proposals",systemImage:"tray")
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
                                    Button("Reject") { review(p,"reject") }
                                    Button("Approve") { review(p,"approve") }.buttonStyle(.borderedProminent)
                                } else if filter == "approved" {
                                    Button("Undo Approval") { review(p,"undo") }
                                } else {
                                    Button("Allow Again") { review(p,"forget") }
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
                    Toggle("Collect Statistics",isOn:binding(\.collect))
                    Spacer()
                    Picker("Retention",selection:binding(\.keepDays)) {
                        ForEach([7,14,30,60,90],id:\.self) { Text("\($0) days").tag($0) }
                    }.frame(width:168)
                }
                Toggle("Include Readings and Short Committed Words",isOn:binding(\.terms))
                Toggle("Include Apps (Bundle ID)",isOn:binding(\.apps))
                HStack {
                    TextField("Excluded bundle IDs (comma-separated)",text:$excluded).textFieldStyle(.roundedBorder)
                    Button("Apply") {
                        binding(\.excluded).wrappedValue = excluded.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
                    }
                }
                Text("Exclusions affect new events only. Shortening retention deletes older statistics.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text("MCP Access").font(.headline)
                Toggle("Share Statistics",isOn:binding(\.share))
                Text("Connected AI can read enabled details, including readings, words and app IDs.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Allow Dictionary, Learned and Pinned Candidates",isOn:binding(\.dictionary))
                Toggle("Accept Word Proposals (Approval Required)",isOn:binding(\.proposals))
                Divider()
                Button("Delete All Statistics…",role:.destructive) { clear = true }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
        }
    }
    func review(_ proposal:Proposal,_ action:String) {
        perform { try store.review(proposal,action:action) }
    }
    func perform(_ change:() throws -> Void) {
        do { try change(); reload() }
        catch { self.error = "Couldn’t update. Refresh and try again." }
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
        } catch { self.error = "Couldn’t load settings or statistics." }
    }
}
