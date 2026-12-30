import Foundation
@main struct LexiconTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = Lexicon(url:base.appending(path:"settings.json"))
        defer { try? FileManager.default.removeItem(at:base) }
        let a = Entry(reading:"へんかん",word:"変換")
        let b = Entry(reading:"へんかん",word:"返還")
        try store.save(a,replacing:nil)
        try store.learn(b.reading,b.word)
        var state = try store.load()
        precondition(state.preferred(a.reading) == ["返還","変換"])
        try store.update { $0.learning = false; $0.prediction = false }
        try store.learn("てすと","テスト")
        state = try store.load()
        precondition(state.preferred(a.reading) == ["変換"] && state.learned?["てすと"] == nil)
        try store.save(b,replacing:a)
        state = try store.load()
        precondition(state.entries == [b] && state.prediction == false)
        try store.save(nil,replacing:b)
        state = try store.load()
        precondition(state.entries.isEmpty)
        precondition(store.reading(for:"変換") == "へんかん")
        precondition(store.reading(for:"ヤーゴ") == "やーご")
        print("PASS lexicon")
    }
}
