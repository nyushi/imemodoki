import Foundation

@main struct StabilityTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
        let store = Lexicon(url:base.appending(path:"settings.json"))
        let key = "へんかん", a = "変換", b = "返還", c = "編纂"
        let legacy = #"{"words":{"へんかん":["変換","転換"]},"custom":123,"learned":{"きょう":"今日"}}"#
        try Data(legacy.utf8).write(to:store.url)
        func state() throws -> Lexicon.Snapshot { try store.load() }
        func pick(_ value:String) throws {
            let previous = try state().preferred(key).first ?? a
            try store.learn(key,value,replacing:previous)
        }
        func verify(_ description:String, _ test:(Lexicon.Snapshot)->Bool) throws {
            let s = try state()
            precondition(test(s),description)
            print("PASS",description)
        }
        try pick(b)
        try verify("no lock after one change") { $0.preferred(key).first == b && $0.lockedPair(key) == nil }
        try pick(b)
        try verify("same word does not count") { $0.stability?.pairs[key]?.changes == 1 }
        try pick(a)
        try verify("one trip still free") { $0.lockedPair(key) == nil }
        try pick(b); try pick(a)
        try verify("two trips pin A and B in order") { $0.lockedPair(key) != nil && $0.preferred(key) == [a,b,"転換"] }
        try pick(b); try pick(c)
        try verify("pin persists across further choices") { $0.preferred(key).first == a && $0.preferred("きょう") == ["今日"] }
        try store.update { $0.changeStability { policy in
            policy.pairs[key]?.original = b; policy.pairs[key]?.alternate = a
        }}
        try verify("swap") { $0.preferred(key) == [b,a,"転換"] }
        try store.update { $0.learning = false }
        try pick(c)
        try verify("learning disabled bypasses lock") { $0.preferred(key) == [a,"転換"] }
        try store.update { $0.learning = true; $0.stability?.enabled = false }
        try pick(b); try pick(a); try pick(b)
        try verify("prevention off preserves normal learning") { $0.preferred(key).first == b && $0.stability?.pairs[key] == nil }
        try store.update { $0.stability?.enabled = true; $0.stability?.trips = 1 }
        try pick(a); try pick(b)
        try verify("one trip option remembers previous learned B") { $0.lockedPair(key)?.original == b }
        try store.update { $0.stability?.pairs[key] = nil }
        try pick(a); try pick(c)
        try verify("third candidate starts new pair") { $0.stability?.pairs[key]?.original == a && $0.stability?.pairs[key]?.changes == 1 }
        try pick(a)
        try store.save(Entry(reading:key,word:"新規"),replacing:nil)
        try verify("registration clears pin") { $0.preferred(key).first == "新規" && $0.stability?.pairs[key] == nil }
        var rule = CandidateStability()
        rule.trips = 1
        rule.record(key,from:a,to:b,at:0)
        rule.record(key,from:b,to:a,at:8*86400)
        precondition(rule.pairs[key]?.locked == false && rule.pairs[key]?.original == b)
        rule.prune(at:16*86400)
        precondition(rule.pairs.isEmpty)
        print("PASS expiry")
        let parsed = try JSONSerialization.jsonObject(with:Data(contentsOf:store.url)) as? [String:Any]
        precondition(parsed?["custom"] as? Int == 123)
        print("PASS legacy settings")
    }
}
