import Foundation

@main struct AgentTests {
    @MainActor static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let store = Lexicon(url:dir.appending(path:"settings.json"))
        let stats = Analytics(url:dir.appending(path:"usage.sqlite3"))
        let mcp = IMEMCP(store:store,stats:stats) { _,personal in personal ? ["個人"] : ["標準"] }
        func check(_ label:String,_ condition:@autoclosure () throws -> Bool) throws {
            let ok = try condition()
            guard ok else { throw NSError(domain:label,code:1) }
            print("PASS",label)
        }
        func blocked(_ name:String,_ args:[String:Any] = [:]) -> Bool {
            (try? mcp.call(name,args)) == nil
        }
        func rows(_ name:String,_ args:[String:Any] = [:]) throws -> [[String:Any]] {
            try mcp.call(name,args)["rows"] as! [[String:Any]]
        }
        let q = ["reading":"へんかん"]
        let request = ["entries":[["reading":"へんかん","word":"返還","source":"slack"]]]
        try check("private defaults",blocked("get_usage_stats") && blocked("get_flapping_words") && blocked("search_words",["query":"へ"]))
        try check("no permission grant",blocked("set_permissions") && blocked("register_word"))
        try check("standard preview",try mcp.call("preview_conversion",q)["candidates"] as? [String] == ["標準"])
        let a = Entry(reading:"へんかん",word:"変換")
        try store.save(a,replacing:nil)
        for _ in 0..<2 { _ = try mcp.call("suggest_words",request) }
        let state = try store.load()
        try check("dedup and no write",state.entries == [a] && state.suggestions?.count == 1)
        let p = state.suggestions!.first!
        try store.review(p,action:"reject")
        _ = try mcp.call("suggest_words",request)
        let rejected = try store.load().suggestions!
        try check("reject persists",rejected.count == 1 && rejected[0].status == "rejected")
        try store.review(rejected[0],action:"forget")
        _ = try mcp.call("suggest_words",request)
        try store.review(store.load().suggestions![0],action:"approve")
        try check("approval preserves existing order",try store.load().preferred(a.reading) == ["変換","返還"])
        try store.review(store.load().suggestions![0],action:"undo")
        try check("undo preserves manual word",try store.load().entries == [a])
        _ = try mcp.call("suggest_words",request)
        try store.review(store.load().suggestions![0],action:"approve")
        let approved = try store.load().suggestions![0]
        try store.save(Entry(reading:"へんかん",word:"返還"),replacing:nil)
        try check("manual edits protected",(try? store.review(approved,action:"undo")) == nil)
        try check("reject invalid and excess fields",blocked("suggest_words",["entries":[["reading":"a","word":"bad"]]]) && blocked("suggest_words",["entries":[["reading":"あ","word":"A","message":"secret"]]]))
        var cfg = AgentSettings()
        let use = Usage(commits:1,conversions:1,firstAccepted:1,candidateMoves:2,segmentEdits:1,predictionsShown:1)
        try stats.record(use,app:"some.app",reading:"へんかん",word:"変換",settings:cfg)
        cfg.share = true
        try store.update { $0.agent = cfg }
        try check("collection off",try rows("get_usage_stats")[0]["commits"] as? Int == 0)
        cfg.collect = true
        cfg.excluded = ["exclude.app"]
        try stats.record(use,app:"some.app",reading:"へんかん",word:"変換",settings:cfg)
        try stats.record(use,app:"exclude.app",reading:"へんかん",word:"変換",settings:cfg)
        try check("details off",blocked("get_usage_stats",["group":"apps"]) && blocked("get_word_stats"))
        cfg.apps = true; cfg.terms = true; cfg.dictionary = true; cfg.proposals = false
        try store.update { $0.agent = cfg }
        try check("anonymous aggregate",try rows("get_word_stats").isEmpty && rows("get_usage_stats",["group":"apps"]).isEmpty)
        for _ in 0..<2 { try stats.record(use,app:"some.app",reading:"へんかん",word:"変換",settings:cfg) }
        try stats.record(Usage(undos:1),app:"some.app",reading:"へんかん",word:"変換",settings:cfg)
        try check("exclusion and totals",try rows("get_usage_stats")[0]["commits"] as? Int == 3)
        try check("grouping",try rows("get_usage_stats",["group":"apps"])[0]["commits"] as? Int == 2)
        try check("word filter",try rows("get_word_stats",q)[0]["firstRate"] as? Double == 1)
        try check("ranking",try rows("get_friction_ranking")[0]["extraActions"] as? Int == 7)
        try check("period comparison",try rows("get_usage_stats",["offsetDays":7])[0]["commits"] as? Int == 0)
        try check("limits",blocked("get_usage_stats",["days":200]) && blocked("get_usage_stats",["limit":false]))
        try check("permissions",blocked("suggest_words",request) && !blocked("search_words",["query":"へん"]))
        try check("no sentences or digit strings",!Analytics.isWord("今日は良い天気です") && !Analytics.isWord("123456"))
        try stats.clear()
        try check("clear",try rows("get_word_stats").isEmpty && rows("get_usage_stats")[0]["commits"] as? Int == 0)
    }
}
