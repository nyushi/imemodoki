import Foundation
import Darwin

struct Entry: Hashable, Identifiable {
    var reading: String
    var word: String
    var learned = false
    var id: Self { self }
}

struct CandidateStability: Codable {
    struct Pair: Codable {
        var original: String
        var alternate: String
        var since: TimeInterval
        var changes = 1
        var locked = false

        func valid(at now: TimeInterval, days: Int) -> Bool {
            locked || (now >= since && now - since <= Double(days) * 86_400)
        }
    }

    var enabled = true
    var trips = 2
    var days = 7
    var pairs: [String:Pair] = [:]

    mutating func prune(at now: TimeInterval) {
        pairs = pairs.filter { $0.value.valid(at:now, days:days) }
    }

    // Called only for a committed change of the first candidate, never on navigation.
    mutating func record(_ reading: String, from first: String?, to word: String, at now: TimeInterval) {
        guard enabled, let first, !first.isEmpty, first.count <= 96 else {
            pairs[reading] = nil
            return
        }
        guard first != word, pairs[reading]?.locked != true else { return }
        if var pair = pairs[reading], pair.valid(at:now, days:days) {
            let returning = !pair.changes.isMultiple(of:2)
            let expected = returning ? (pair.alternate, pair.original) : (pair.original, pair.alternate)
            if first == expected.0 && word == expected.1 {
                pair.changes += 1
                pair.locked = returning && pair.changes / 2 >= trips
                pairs[reading] = pair
                return
            }
        }
        pairs[reading] = Pair(original:first, alternate:word, since:now)
    }
}

struct Lexicon {
    static let shared = Lexicon(url: URL.homeDirectory.appending(path: "Library/Application Support/Imemodoki/settings.json"))
    let url: URL
    private let cache = SnapshotCache()
    init(url: URL) { self.url = url }

    /// Includes inode and nanosecond timestamps to notice atomic replacements
    /// from dictionary/MCP helpers even when byte count is the same.
    private struct Revision: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedS: Int
        let modifiedNS: Int
        let changedS: Int
        let changedNS: Int
        init?(_ data: stat) {
            guard data.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
            device = data.st_dev
            inode = data.st_ino
            size = data.st_size
            modifiedS = data.st_mtimespec.tv_sec
            modifiedNS = data.st_mtimespec.tv_nsec
            changedS = data.st_ctimespec.tv_sec
            changedNS = data.st_ctimespec.tv_nsec
        }
    }

    private final class SnapshotCache {
        let lock = NSLock()
        var value: (Revision, Snapshot)?
        func clear() { lock.withLock { value = nil } }
    }

    private func revision() -> Revision? {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { return nil }
        return Revision(info)
    }

    struct Snapshot: Decodable {
        var words: [String:[String]] = [:]
        var learned: [String:String]?
        var learning: Bool?
        var prediction: Bool?
        var stability: CandidateStability?
        var agent: AgentSettings?
        var suggestions: [Proposal]?
        mutating func changeStability(_ edit: (inout CandidateStability) -> Void) {
            var rule = stability ?? CandidateStability()
            edit(&rule)
            stability = rule
        }
        func lockedPair(_ reading: String) -> CandidateStability.Pair? {
            guard learning != false, let policy = stability, policy.enabled,
                  let pair = policy.pairs[reading], pair.locked else { return nil }
            return pair
        }
        var entries: [Entry] {
            words.flatMap { k, list in list.map { Entry(reading: k, word: $0) } }
                + (learned ?? [:]).map { Entry(reading: $0.key, word: $0.value, learned: true) }
        }
        func preferred(_ reading: String) -> [String] {
            let list = words[reading] ?? []
            if let pair = lockedPair(reading) {
                return [pair.original, pair.alternate] + list.filter { $0 != pair.original && $0 != pair.alternate }
            }
            guard learning != false, let first = learned?[reading] else { return list }
            return [first] + list.filter { $0 != first }
        }
    }

    func load() throws -> Snapshot {
        // Do not hold the cache lock while reading/decoding files. Cache only
        // a stable revision, and always check metadata again on the next read.
        let before = revision()
        if let before, let existing = cache.lock.withLock({ cache.value }), existing.0 == before {
            return existing.1
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            cache.clear()
            return Snapshot()
        }
        let loaded = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
        if let before, revision() == before {
            cache.lock.withLock { cache.value = (before, loaded) }
        } else {
            cache.clear()
        }
        return loaded
    }

    // Both the editor and the input method can write. Lock across read/modify/rename.
    func update(_ change: (inout Snapshot) -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
        // Decode both the typed snapshot and unknown fields from the very
        // same bytes, read once under the cross-process writer lock.
        var state = Snapshot()
        var json: [String:Any] = ["delay":350, "punctuation":[",":"、",".":"。","!":"!","?":"?"]]
        if FileManager.default.fileExists(atPath: url.path) {
            let raw = try Data(contentsOf: url)
            state = try JSONDecoder().decode(Snapshot.self, from: raw)
            guard let object = try JSONSerialization.jsonObject(with: raw) as? [String:Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = object
        }
        state.stability?.prune(at: Date().timeIntervalSince1970)
        change(&state)
        if let prefs = state.agent {
            json["agent"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(prefs))
        }
        if let list = state.suggestions {
            json["suggestions"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(list))
        }
        if let policy = state.stability {
            json["stability"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(policy))
        }
        json["words"] = state.words
        json["learned"] = state.learned ?? [:]
        json["prediction"] = state.prediction ?? true
        json["learning"] = state.learning ?? true
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        cache.clear()
    }
    func save(_ entry: Entry?, replacing old: Entry?) throws {
        try update { s in
            // Manual edits take ownership; stale AI undo must never delete them.
            s.suggestions?.removeAll { p in
                [entry,old].compactMap { $0 }.contains { !$0.learned && p.reading == $0.reading && p.word == $0.word }
            }
            if let old {
                s.stability?.pairs[old.reading] = nil
                if old.learned {
                    if s.learned?[old.reading] == old.word { s.learned?[old.reading] = nil }
                } else {
                    s.words[old.reading]?.removeAll { $0 == old.word }
                    if s.words[old.reading]?.isEmpty == true { s.words[old.reading] = nil }
                }
            }
            if let entry {
                s.stability?.pairs[entry.reading] = nil
                s.learned?[entry.reading] = nil
                s.words[entry.reading] = [entry.word] + (s.words[entry.reading] ?? []).filter { $0 != entry.word }
            }
        }
    }
    func learn(_ reading: String, _ word: String, replacing first: String? = nil) throws {
        guard !reading.isEmpty, reading.count <= 48, word.count <= 96,
              reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }),
              !word.isEmpty, word != first else { return }
        let snapshot = try load()
        guard snapshot.learning != false, snapshot.lockedPair(reading) == nil else { return }
        try update { s in
            guard s.learning != false, s.lockedPair(reading) == nil else { return }
            s.changeStability { rule in
                rule.record(reading, from:first, to:word, at:Date().timeIntervalSince1970)
            }
            var history = s.learned ?? [:]
            history[reading] = s.words[reading]?.first == word ? nil : word
            s.learned = history
        }
    }
    static func hiragana(_ text: String) -> String {
        text.components(separatedBy:"ー").map {
            $0.applyingTransform(.hiraganaToKatakana, reverse:true) ?? $0
        }.joined(separator:"ー")
    }
    func reading(for text: String) -> String? {
        if let entry = (try? load())?.entries.first(where: { $0.word == text }) { return entry.reading }
        let kana = Self.hiragana(text)
        if kana.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }) { return kana }
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRangeMake(0,text.utf16.count),
            kCFStringTokenizerUnitWordBoundary, Locale(identifier:"ja_JP") as CFLocale) else { return nil }
        var result = ""
        while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  let reading = latin.applyingTransform(.latinToHiragana, reverse:false) else { return nil }
            result += reading
        }
        return result.isEmpty ? nil : result
    }
}

struct AgentSettings: Codable, Equatable {
    var collect = false
    var share = false
    var terms = false
    var apps = false
    var excluded: [String] = []
    var keepDays = 30
    var retention: Int { min(90,max(1,keepDays)) }
    var dictionary = false
    var proposals = true
}

struct Proposal: Codable, Identifiable {
    var id = UUID()
    let reading: String
    let word: String
    let source: String
    var status = "pending"
}

extension Lexicon {
    enum AgentError: Error { case blocked, invalid, conflict }
    func propose(_ entries:[Proposal]) throws -> Int {
        guard (1...30).contains(entries.count), entries.allSatisfy({ p in
            (1...48).contains(p.reading.count) && p.reading.allSatisfy { ("ぁ"..."ゖ").contains($0) || $0 == "ー" }
            && (1...96).contains(p.word.count) && p.word == p.word.trimmingCharacters(in:.whitespacesAndNewlines)
            && !p.word.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format })
            && ["slack","notion","github","other"].contains(p.source)
        }) else { throw AgentError.invalid }
        var added = 0
        var permitted = false
        try update { s in
            guard s.agent?.proposals != false else { return }
            permitted = true
            var list = s.suggestions ?? []
            for entry in entries where list.count < 1000 {
                guard !s.words[entry.reading,default:[]].contains(entry.word),
                      !list.contains(where:{$0.reading == entry.reading && $0.word == entry.word}) else { continue }
                list.append(entry)
                added += 1
            }
            s.suggestions = list
        }
        guard permitted else { throw AgentError.blocked }
        return added
    }
    func review(_ entry: Proposal, action:String) throws {
        var done = false
        try update { s in
            guard var list = s.suggestions, let i = list.firstIndex(where:{$0.id == entry.id && $0.status == entry.status}) else { return }
            let p = list[i]
            switch (p.status,action) {
            case ("pending","approve"):
                guard !s.words[p.reading,default:[]].contains(p.word) else { return }
                s.words[p.reading,default:[]].append(p.word)
                list[i].status = "approved"
            case ("pending","reject"): list[i].status = "rejected"
            case ("approved","undo"):
                s.words[p.reading]?.removeAll { $0 == p.word }
                if s.words[p.reading]?.isEmpty == true { s.words[p.reading] = nil }
                if s.learned?[p.reading] == p.word { s.learned?[p.reading] = nil }
                if let pair = s.stability?.pairs[p.reading], [pair.original,pair.alternate].contains(p.word) {
                    s.stability?.pairs[p.reading] = nil
                }
                list.remove(at:i)
            case ("rejected","forget"): list.remove(at:i)
            default: return
            }
            done = true
            s.suggestions = list
        }
        guard done else { throw AgentError.conflict }
    }
}
