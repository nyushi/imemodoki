import Foundation

@main struct CacheAndBatchTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("settings.json")
        try Data(#"{"custom":123,"words":{"よみ":["読み"]}}"#.utf8).write(to:file, options:.atomic)
        let a = Lexicon(url: file), b = Lexicon(url: file)
        precondition(try! a.load().preferred("よみ") == ["読み"])
        precondition(try! a.load().preferred("よみ") == ["読み"])
        try b.save(Entry(reading:"よみ",word:"詠み"), replacing: Entry(reading:"よみ",word:"読み"))
        precondition(try! a.load().preferred("よみ") == ["詠み"])
        try b.learn("よみ","黄泉",replacing:"詠み")
        precondition(try! a.load().preferred("よみ").first == "黄泉")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf:file)) as! [String: Any]
        precondition(json["custom"] as? Int == 123)
        try FileManager.default.removeItem(at:file)
        precondition(try! a.load().words.isEmpty)
        print("PASS independent Lexicon snapshots notice atomic replacements/deletion; unknown fields preserved")

        var settings = AgentSettings()
        let usage = Usage(commits: 1)
        precondition(Analytics.key(usage, app:"test.app", reading:"よみ", word:"読み", settings:settings) == nil)
        settings.collect = true
        let anonymous = Analytics.key(usage, app:"test.app", reading:"よみ", word:"読み",settings:settings)!
        precondition(anonymous.app.isEmpty && anonymous.reading.isEmpty && anonymous.word.isEmpty)
        var batch = AnalyticsBatch(capacity:2)
        batch.add(usage,key:anonymous,settings:settings)
        batch.add(Usage(commits:2),key:anonymous,settings:settings)
        precondition(batch.rows[anonymous]?.commits == 3)
        let key2 = Analytics.Key(day:anonymous.day,app:"x",reading:"",word:"")
        let key3 = Analytics.Key(day:anonymous.day,app:"y",reading:"",word:"")
        batch.add(usage,key:key2,settings:settings)
        batch.add(usage,key:key3,settings:settings)
        precondition(batch.rows.count == 2 && batch.dropped == 1)
        precondition(batch.permitted(by: settings))
        settings.terms = true
        precondition(!batch.permitted(by: settings))
        batch.add(usage,key:key3,settings:settings)
        precondition(batch.rows.count == 1 && batch.dropped == 0)
        settings.collect = false
        precondition(!batch.permitted(by:settings))
        print("PASS analytics disabled path, sanitization, aggregate coalescing, bounded backlog, privacy setting invalidation")

        var reader = MCPLineReader(limit:4)
        var lines: [Data?] = []
        reader.consume(Data("a".utf8)) { lines.append($0) }
        reader.consume(Data("bc\n12345".utf8)) { lines.append($0) }
        reader.consume(Data("678\nok\nend".utf8)) { lines.append($0) }
        reader.finish { lines.append($0) }
        precondition(lines.count == 4 && lines[0] == Data("abc".utf8) && lines[1] == nil &&
                     lines[2] == Data("ok".utf8) && lines[3] == Data("end".utf8))
        print("PASS MCP bounded fragmented lines, oversized recovery and final line")
    }
}
