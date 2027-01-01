// Standalone AppKit adapter for VoiceComposition. Compile only with VoiceComposition.swift.
import AppKit
@MainActor final class IMKTextInput {
 var insertions = 0
 let t = NSTextView(frame: NSRect(x:0,y:0,width:500,height:200))
 func selectedRange()->NSRange { t.selectedRange() }
 func markedRange()->NSRange { t.markedRange() }
 func string(from span:NSRange,actualRange: NSRangePointer)->String? { t.attributedSubstring(forProposedRange:span, actualRange:actualRange)?.string }
 func setMarkedText(_ text:String,selectionRange:NSRange,replacementRange:NSRange) { t.setMarkedText(text,selectedRange:selectionRange,replacementRange:replacementRange) }
 func insertText(_ text:String,replacementRange:NSRange) { insertions += 1; t.insertText(text,replacementRange:replacementRange) }
}
@main struct Run {
 @MainActor static func main() {
 _ = NSApplication.shared
 let c = IMKTextInput()
 c.t.string="前後"
 c.t.setSelectedRange(NSRange(location:1,length:0))
 let live = VoiceComposition(c)
 precondition(live.isCurrentSelection)
 for partial in ["あ","明日","明日の会議","明日の会議は午後"] {
     live.preview(partial)
     precondition(c.t.string == "前後" && !c.t.hasMarkedText() && c.insertions == 0)
 }
 let final = "明日の会議は午後3時です。最後まで入力します。"
 live.commit(final)
 live.commit(final)
 precondition(c.t.string == "前" + final + "後" && !c.t.hasMarkedText() && c.insertions == 1)
 c.t.setSelectedRange(NSRange(location:1,length:final.utf16.count))
 let selected = VoiceComposition(c)
 selected.preview("途中")
 selected.discard()
 selected.commit("遅れて届いた結果")
 precondition(c.t.string == "前" + final + "後" && c.insertions == 1)
 let replace = VoiceComposition(c)
 replace.preview("途中")
 replace.commit("確定")
 precondition(c.t.string == "前確定後" && !c.t.hasMarkedText() && c.insertions == 2)
 let moved = VoiceComposition(c)
 c.t.setSelectedRange(NSRange(location:0,length:0))
 precondition(!moved.isCurrentSelection)
 moved.commit("別の位置")
 precondition(c.t.string == "前確定後" && c.insertions == 2)
 print("PASS panel-only, complete final once, cancel, replace, moved caret")
 c.t.string="前後"
 c.t.setSelectedRange(NSRange(location:1,length:0))
 let d = VoiceComposition(c, inline: true)
 d.preview("す")
 d.preview("スラック")
 precondition(c.t.string=="前スラック後" && c.t.hasMarkedText())
 print(c.t.string,c.selectedRange(),c.markedRange())
 d.commit("Slack")
 print(c.t.string,c.selectedRange(),c.markedRange())
 precondition(c.t.string=="前Slack後" && !c.t.hasMarkedText())
 let e = VoiceComposition(c, inline: true)
 e.preview("テスト")
 e.discard()
 precondition(c.t.string=="前Slack後" && !c.t.hasMarkedText())
 c.t.setSelectedRange(NSRange(location:1,length:5))
 let f = VoiceComposition(c, inline: true)
 f.preview("てすと")
 f.discard()
 precondition(c.t.string=="前Slack後")
 print("PASS compose, commit, cancel, selection")
 }
}
