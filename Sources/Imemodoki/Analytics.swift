import Foundation
import SQLite3

struct Usage {
    var commits = 0
    var conversions = 0
    var firstAccepted = 0
    var candidateMoves = 0
    var segmentEdits = 0
    var undos = 0
    var reconversions = 0
    var predictionsShown = 0
    var predictionsAccepted = 0
    var values: [Int] {
        [commits, conversions, firstAccepted, candidateMoves, segmentEdits, undos,
         reconversions, predictionsShown, predictionsAccepted]
    }
}

// Daily counters only. No timestamps, ordered events, document text or keystrokes.
struct Analytics {
    let url: URL
    static let shared = Analytics(url: Lexicon.shared.url.deletingLastPathComponent().appending(path:"usage.sqlite3"))
    static let queue = DispatchQueue(label:"local.imemodoki.analytics",qos:.utility)
    static let names = ["commits","conversions","firstAccepted","candidateMoves","segmentEdits",
                        "undos","reconversions","predictionsShown","predictionsAccepted"]
    enum Failure: Error { case storage, invalid }
    static func day(_ ago: Int = 0) -> String {
        let calendar = Calendar(identifier:.gregorian)
        let c = calendar.dateComponents([.year,.month,.day], from:calendar.date(byAdding:.day,value:-ago,to:Date())!)
        return String(format:"%04d-%02d-%02d",c.year!,c.month!,c.day!)
    }

    private func database<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(url.path,&handle) == SQLITE_OK, let db = handle else { throw Failure.storage }
        sqlite3_busy_timeout(db,1500)
        let cols = Self.names.map { $0 + " INTEGER NOT NULL" }.joined(separator:",")
        try execute(db,"CREATE TABLE IF NOT EXISTS daily(day TEXT,app TEXT,reading TEXT,word TEXT,\(cols),PRIMARY KEY(day,app,reading,word)) WITHOUT ROWID")
        return try action(db)
    }
    private func execute(_ db:OpaquePointer,_ sql:String,_ params:[String] = [],
                         row: ((OpaquePointer)->Void)? = nil) throws {
        var stmt:OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let s = stmt else { throw Failure.storage }
        for (i,v) in params.enumerated() {
            guard sqlite3_bind_text(s,Int32(i+1),v,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else { throw Failure.storage }
        }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: row?(s)
            case SQLITE_DONE: return
            default: throw Failure.storage
            }
        }
    }
    func clear() throws {
        try database { db in
            try execute(db,"PRAGMA secure_delete=ON")
            try execute(db,"DELETE FROM daily")
        }
    }
    func prune(_ settings: AgentSettings) throws {
        try database { db in try execute(db,"DELETE FROM daily WHERE day < ?",[Self.day(settings.retention-1)]) }
    }
    static func isWord(_ word:String) -> Bool {
        guard (1...16).contains(word.count),word.allSatisfy({ $0.isLetter || $0 == "ー" }),
              let tokenizer = CFStringTokenizerCreate(nil,word as CFString,CFRangeMake(0,word.utf16.count),
              kCFStringTokenizerUnitWordBoundary, Locale(identifier:"ja_JP") as CFLocale),
              CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 else { return false }
        let span = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        return span.location == 0 && span.length == word.utf16.count
    }
    func record(_ use: Usage, app:String, reading:String, word:String, settings:AgentSettings) throws {
        guard settings.collect, !app.isEmpty, !settings.excluded.contains(app),
              !app.hasPrefix("local.ImemodokiProbe"), use.values.contains(where:{$0>0}) else { return }
        let term = settings.terms && (1...12).contains(reading.count)
            && reading.allSatisfy { ("ぁ"..."ゖ").contains($0) || $0 == "ー" }
            && Self.isWord(word)
        let keys = [Self.day(),settings.apps ? app : "",term ? reading : "",term ? word : ""]
        let args = keys + use.values.map(String.init)
        let sums = Self.names.map { "\($0)=\($0)+excluded.\($0)" }.joined(separator:",")
        let marks = Array(repeating:"?",count:args.count).joined(separator:",")
        try database { db in
            try execute(db,"DELETE FROM daily WHERE day < ?",[Self.day(settings.retention-1)])
            try execute(db,"INSERT INTO daily VALUES (\(marks)) ON CONFLICT(day,app,reading,word) DO UPDATE SET \(sums)",args)
        }
    }
    func report(group:String,days:Int,offset:Int,limit:Int,reading:String = "",settings:AgentSettings) throws -> [[String:Any]] {
        guard (1...90).contains(days),(0...89).contains(offset),(1...100).contains(limit) else { throw Failure.invalid }
        let dimensions:[String]
        switch group {
        case "summary": dimensions = []
        case "daily": dimensions = ["day"]
        case "apps" where settings.apps: dimensions = ["app"]
        case "stress" where settings.terms: dimensions = ["reading"]
        case "words" where settings.terms: dimensions = ["reading","word"]
        default: throw Failure.invalid
        }
        var conditions = ["day >= ?","day <= ?"]
        var args = [Self.day(min(settings.retention,days+offset)-1),Self.day(offset)]
        if let key = dimensions.first { conditions.append("\(key) <> ''") }
        if !reading.isEmpty {
            guard settings.terms else { throw Failure.invalid }
            conditions.append("reading = ?")
            args.append(reading)
        }
        var fields = dimensions + Self.names.map { "COALESCE(SUM(\($0)),0)" }
        fields.append("MAX(day)")
        let order = group == "daily" ? "day DESC" : group == "stress" ? "SUM(candidateMoves+segmentEdits+undos+reconversions) DESC" : "SUM(commits) DESC"
        var sql = "SELECT " + fields.joined(separator:",") + " FROM daily WHERE " + conditions.joined(separator:" AND ")
        if !dimensions.isEmpty { sql += " GROUP BY " + dimensions.joined(separator:",") + " ORDER BY " + order }
        sql += " LIMIT \(limit)"
        return try database { db in
            try execute(db,"DELETE FROM daily WHERE day < ?",[Self.day(settings.retention-1)])
            var result:[[String:Any]] = []
            try execute(db,sql,args) { row in
                var item:[String:Any] = [:]
                for (i,key) in dimensions.enumerated() { item[key] = String(cString:sqlite3_column_text(row,Int32(i))) }
                let counts = Self.names.indices.map { Int(sqlite3_column_int64(row,Int32(dimensions.count+$0))) }
                for (key,n) in zip(Self.names,counts) { item[key] = n }
                if let last = sqlite3_column_text(row,Int32(fields.count-1)) { item["lastDay"] = String(cString:last) }
                item["extraActions"] = counts[3]+counts[4]+counts[5]+counts[6]
                if counts[1] > 0 { item["firstRate"] = Double(counts[2])/Double(counts[1]) }
                if counts[7] > 0 { item["predictionRate"] = Double(counts[8])/Double(counts[7]) }
                result.append(item)
            }
            return result
        }
    }
}
