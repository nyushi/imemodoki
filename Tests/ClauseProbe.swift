// Compile with the IME sources and call runClauseProbe from a test main.
import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

@MainActor func runClauseProbe() {
    let engine = Engine()
    let input = engine.compose("nagaibunshouwoippatsudedashitatokini")
    var candidates: [Candidate] = []
    _ = engine.candidates(input, personal: false) { candidates = $0 }
    let sentence = candidates[0]
    let reading = input.convertTarget
    let parts = ClauseEditor.split(sentence, reading: reading)
    print(parts.map { $0.text })
    var editor = ClauseEditor(parts: parts, reading: reading, text: sentence.text)!
    precondition(editor.parts.allSatisfy { $0.correction == nil })
    let saved = editor
    editor.move("f")
    editor.move("f")
    precondition(editor.current.reading == "いっぱつで")
    let head = editor.head, tail = editor.tail
    let previous = editor.current.text
    let replacement = previous == "一発で" ? "壱発で" : "一発で"
    editor.choose(replacement)
    editor.move("e")
    editor.move("a")
    editor.move("b")
    precondition(editor.position == 0)
    editor.move("f")
    editor.move("f")
    precondition(editor.head == head && editor.tail == tail && editor.current.text == replacement)
    let changes = editor.parts.compactMap(\.correction)
    precondition(changes.count == 1 && changes[0].reading == "いっぱつ" && changes[0].new == String(replacement.dropLast()))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Lexicon(url: folder.appendingPathComponent("settings.json"))
    for edit in changes { try! store.learn(edit.reading, edit.new, replacing: edit.old) }
    let snapshot = try! store.load()
    precondition(snapshot.learned?.count == 1 && snapshot.learned?["いっぱつ"] == changes[0].new)
    precondition(saved.parts.map(\.text).joined() == sentence.text)
    precondition(saved.parts.compactMap(\.correction).isEmpty)
    editor.choose(previous)
    precondition(editor.current.correction == nil)
    editor.resize(by: -1) { $0 }
    precondition(editor.current.reading == "いっぱつ")
    editor.resize(by: 1) { $0 }
    precondition(editor.parts.map(\.reading).joined() == reading && editor.head == head)
    precondition(ClauseEditor(parts: parts, reading: reading, text: "別の候補") == nil)
    precondition(ClauseEditor.split(sentence, reading: "違う読み").isEmpty)
    print("PASS navigation, preservation, resizing, learning, mismatched readings")
}
