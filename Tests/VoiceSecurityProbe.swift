import Foundation

@main struct VoiceSecurityProbe {
    static func main() {
        precondition(VoiceText.visible("日本語\n次\t項目\r") == "日本語⏎次⇥項目␍")
        precondition(VoiceText.visible("英語 English") == "英語 English")
        precondition(VoiceText.visible("a\u{1B}b") == "a⟦U+1B⟧b")
        precondition(VoiceText.isTerminal("com.googlecode.iterm2"))
        precondition(VoiceText.isTerminal("com.mitchellh.ghostty"))
        precondition(!VoiceText.isTerminal("com.apple.TextEdit"))
        for unsafe in ["前\n後", "a\r", "a\t", "a\u{1B}b"] {
            precondition(!VoiceText.canInsert(unsafe, terminal: true))
            precondition(VoiceText.canInsert(unsafe, terminal: false))
        }
        precondition(VoiceText.canInsert("通常の日本語入力", terminal: true))
        print("PASS visible controls and terminal-only refusal; ordinary multiline allowed")
    }
}
