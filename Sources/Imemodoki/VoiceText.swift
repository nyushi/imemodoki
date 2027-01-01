import Foundation
import NaturalLanguage

struct VoiceText {
    private let terms: [String:String]
    private let longest: Int
    private let questionMark: String
    init(words: [String:[String]], questionMark: String = "?") {
        self.questionMark = questionMark
        terms = words.compactMapValues { values in
            guard values.count == 1, let word = values.first, !word.isEmpty else { return nil }
            return word
        }.filter { $0.key.count >= 3 && $0.key.range(of: "^[ぁ-ゖー]+$", options: .regularExpression) != nil }
        longest = terms.keys.map(\.count).max() ?? 0
    }

    // Make embedded line breaks and controls visible in the single-line HUD.
    static func visible(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x0A: return "⏎"
            case 0x0D: return "␍"
            case 0x09: return "⇥"
            default:
                return (CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)) ? "⟦U+" + String(scalar.value, radix: 16, uppercase: true) + "⟧" : String(scalar)
            }
        }.joined()
    }

    static func isTerminal(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm"].contains(bundle.lowercased())
    }

    // A dictation containing newlines/control keys may submit or run terminal input.
    // Keep multiline ordinary text intact; only the known terminal case is rejected.
    static func canInsert(_ text: String, terminal: Bool) -> Bool {
        !terminal || !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }
    }

    // Preserve English word boundaries, line breaks and intentional full-width spaces.
    private static let spacing = try! NSRegularExpression(
        pattern: #"(?<=[\p{Han}\p{Hiragana}\p{Katakana}ー]) +(?=[A-Za-z0-9])|(?<=[A-Za-z0-9]) +(?=[\p{Han}\p{Hiragana}\p{Katakana}ー])"#)
    static func clean(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return spacing.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "")
    }

    // Run after dictionary substitutions so both HUD and commit use the same punctuation.
    private static let question = try! NSRegularExpression(pattern: #"[ 　]*[？?]"#)
    func apply(_ raw: String) -> String {
        let value = replaceTerms(raw)
        guard value.contains("？") || value.contains("?") else { return value }
        return Self.question.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
            withTemplate: NSRegularExpression.escapedTemplate(for: questionMark))
    }

    private func replaceTerms(_ raw: String) -> String {
        let text = Self.clean(raw)
        guard longest > 0 else { return text }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = text
        let tokens = tokenizer.tokens(for: text.startIndex..<text.endIndex)
        var result = "", cursor = text.startIndex
        for (i, token) in tokens.enumerated() where token.lowerBound >= cursor {
            let start = token.lowerBound
            var match: (String.Index, String)?
            for next in tokens[i...] {
                let part = text[start..<next.upperBound]
                guard part.count <= longest, part.allSatisfy({ ("ぁ"..."ゖ").contains($0) || ("ァ"..."ヶ").contains($0) || $0 == "ー" }) else { break }
                if part.count < 3 { continue }
                let key = String(part).applyingTransform(.hiraganaToKatakana, reverse: true) ?? String(part)
                if let word = terms[key] { match = (next.upperBound, word) }
            }
            if let (end, word) = match {
                result += text[cursor..<start] + word
                cursor = end
            }
        }
        return result + text[cursor...]
    }
}
