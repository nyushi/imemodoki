import KanaKanjiConverterModuleWithDefaultDictionary

struct ClauseEditor {
    struct Part {
        let reading: String
        let initial: String
        var text: String
        let suffix: String
        var edited = false

        init(_ reading: String, _ text: String, suffix: String = "") {
            self.reading = reading
            self.initial = text
            self.text = text
            if !suffix.isEmpty {
                self.suffix = suffix
            } else if let end = text.last, "をがはにでとのもへ".contains(end),
                      reading.last == end, text.count > 1, text.dropLast().last?.unicodeScalars.first?.properties.isIdeographic == true {
                self.suffix = String(end)
            } else {
                self.suffix = ""
            }
        }

        var correction: (reading: String, old: String, new: String)? {
            guard edited, text != initial else { return nil }
            if !suffix.isEmpty, text.hasSuffix(suffix), text.count > suffix.count {
                return (String(reading.dropLast(suffix.count)), String(initial.dropLast(suffix.count)),
                        String(text.dropLast(suffix.count)))
            }
            return (reading, initial, text)
        }
    }

    private(set) var parts: [Part]
    private(set) var position = 0
    var current: Part { parts[position] }
    var head: String { parts.prefix(position).map(\.text).joined() }
    var tail: String { parts.dropFirst(position + 1).map(\.text).joined() }
    var remaining: String { parts.dropFirst(position).map(\.reading).joined() }

    init?(parts: [Part], reading: String, text: String) {
        guard parts.count > 1, parts.allSatisfy({ !$0.reading.isEmpty && !$0.text.isEmpty }),
              parts.map(\.reading).joined() == reading, parts.map(\.text).joined() == text else { return nil }
        self.parts = parts
    }

    // Use the selected candidate's own dictionary spans. Never guess offsets
    // from the number of displayed kanji or from another candidate.
    static func split(_ candidate: Candidate, reading: String) -> [Part] {
        var data = candidate.data[...]
        var rest = reading[...]
        var parts: [Part] = []
        while !data.isEmpty {
            let clause = Candidate.makePrefixClauseCandidate(data: data)
            guard !clause.data.isEmpty else { return [] }
            let kana = Lexicon.hiragana(clause.data.map(\.ruby).joined())
            guard !kana.isEmpty, rest.hasPrefix(kana) else { return [] }
            // Some dictionary entries include the preceding particle ("で出し").
            // Split only where both the surface and its reading confirm the boundary.
            var start = 0
            for item in clause.data.dropFirst().reversed() {
                guard item.word == Lexicon.hiragana(item.ruby) else { break }
                start += item.word.count
            }
            let suffix = String(kana.suffix(start))
            var head = "", ruby = ""
            for item in clause.data {
                var word = item.word
                var sound = Lexicon.hiragana(item.ruby)
                if !head.isEmpty, let particle = word.first, "をがはにでとのもへ".contains(particle),
                   sound.first == particle, word.contains(where: { $0.unicodeScalars.first?.properties.isIdeographic == true }) {
                    parts.append(Part(ruby + String(particle), head + String(particle), suffix: String(particle)))
                    head = ""
                    ruby = ""
                    word.removeFirst()
                    sound.removeFirst()
                }
                head += word
                ruby += sound
            }
            parts.append(Part(ruby, head, suffix: suffix.count < ruby.count ? suffix : ""))
            rest = rest.dropFirst(kana.count)
            data = data.dropFirst(clause.data.count)
        }
        guard rest.isEmpty, parts.map(\.text).joined() == candidate.text else { return [] }
        return parts
    }

    mutating func choose(_ value: String) {
        parts[position].text = value
        parts[position].edited = true
    }

    mutating func move(_ key: String) {
        switch key {
        case "a": position = 0
        case "e": position = parts.count - 1
        case "f": position = min(position + 1, parts.count - 1)
        case "b": position = max(0, position - 1)
        default: break
        }
    }

    // Only rebuild the two spans touching the moved boundary.
    mutating func resize(by delta: Int, convert: (String) -> String) {
        let n = current.reading.count + delta
        let end = min(position + 2, parts.count)
        let pair = parts[position..<end].map(\.reading).joined()
        guard n > 0, n <= pair.count else { return }
        let left = String(pair.prefix(n)), right = String(pair.dropFirst(n))
        var replacement = [Part(left, convert(left))]
        if !right.isEmpty { replacement.append(Part(right, convert(right))) }
        parts.replaceSubrange(position..<end, with: replacement)
    }
}
