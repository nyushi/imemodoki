import AppKit
import Carbon

@main struct HistoryProbe {
    @MainActor static func main() {
        _ = NSApplication.shared
        for minutes in [0,1,2,3,5,99] {
            let limit = RecordingLimit(minutes: minutes)
            let end = [1,2,3,5].contains(minutes) ? minutes * 60 : 180
            precondition(!limit.warning(at:end-31) && limit.warning(at:end-30))
            precondition(!limit.expired(at:end-1) && limit.expired(at:end))
        }
        let h = VoiceHistory.shared
        h.enabled = true
        h.minutes = 60
        h.limit = 20
        let now = Date()
        var log = VoiceLog()
        log.items = [0.0, 3599, 3600].map { VoiceLog.Item(text:"sample",date:now.addingTimeInterval(-$0)) }
        log.trim(now:now,limit:20,minutes:60)
        precondition(log.items.count == 2)
        for i in 1...25 {
            precondition(h.deliver("サンプル \(i)") { h.log.items.first?.text == "サンプル \(i)" })
        }
        precondition(h.log.items.count == 20 && h.log.items.last?.text == "サンプル 6")
        precondition(!h.deliver("明日の会議は午後3時からです。よろしくお願いします。") { false })
        precondition(h.visible && h.current?.text.hasPrefix("明日") == true)
        func key(_ code:UInt16, _ s:String, _ mods:NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:mods,timestamp:0,windowNumber:0,context:nil,
                                         characters:s,charactersIgnoringModifiers:s,isARepeat:false,keyCode:code)!
            precondition(h.handle(event))
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.4))
        key(45,"n",.control)
        precondition(h.current?.text == "サンプル 25")
        key(35,"p",.control)
        precondition(h.current?.text.hasPrefix("明日") == true)
        key(125,"")
        key(2,"d",.control)
        precondition(h.current?.text == "サンプル 24" && h.entries.count == 19)
        key(126,"")
        h.retry = { _ in false }
        key(36,"\r")
        precondition(h.visible)
        var result = ""
        h.retry = { result = $0; return true }
        key(36,"\r")
        precondition(!h.visible && result.hasPrefix("明日"))
        h.toggle()
        key(53,"")
        precondition(!h.visible)
        h.clear()
        h.enabled = false
        precondition(h.deliver("no history") { true } && h.entries.isEmpty)
        precondition(!h.deliver("一時表示") { false } && h.current?.text == "一時表示" && h.log.items.isEmpty)
        h.close()
        precondition(h.entries.isEmpty)
        h.recoverPartial("途中")
        precondition(h.current?.text == "途中" && h.log.items.isEmpty)
        h.close()
        h.enabled = true
        h.recoverPartial("復旧")
        precondition(h.current?.text == "復旧" && h.notice.contains("Partial"))
        h.close()
        precondition(h.entries.count == 1)
        print("PASS recording limits, warning, partial recovery")
        print("PASS expiry, count, order, retry, keyboard navigation, deletion, disabled, temporary recovery")
    }
}
