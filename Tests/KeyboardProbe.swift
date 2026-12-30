import Cocoa
let app = NSApplication.shared
let w = NSWindow(contentRect: NSRect(x:100,y:100,width:400,height:100),styleMask:[.titled],backing:.buffered,defer:false)
let t = NSTextView(frame:w.contentView!.bounds)
w.title = "Imemodoki 入力確認"
w.contentView = t
func wait(_ n:Double){RunLoop.main.run(until:Date().addingTimeInterval(n))}
app.setActivationPolicy(.regular)
DispatchQueue.main.async {
app.activate(ignoringOtherApps:true)
w.makeKeyAndOrderFront(nil)
w.makeFirstResponder(t)
DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
let c = t.inputContext!
let old = c.selectedKeyboardInputSource
guard let id = c.keyboardInputSources?.first(where:{$0.contains("Imemodoki")}) else {print("unavailable");exit(1)}
c.selectedKeyboardInputSource = id
DispatchQueue.main.asyncAfter(deadline:.now()+0.7) {
print(id,c.selectedKeyboardInputSource == id,w.isKeyWindow)
if c.selectedKeyboardInputSource == id {
var failures = 0
func key(_ code: Int, _ flags: CGEventFlags = []) {
    let cg = CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: true)!
    cg.flags = flags
    t.keyDown(with: NSEvent(cgEvent: cg)!)
    wait(0.025)
}
func ctrl(_ code: Int) { key(code, .maskControl) }
func check(_ expected: String, marked: Bool = false) {
    let ok = t.string == expected && t.hasMarkedText() == marked
    print(ok ? "PASS" : "FAIL", expected, t.string, t.hasMarkedText())
    if !ok { failures += 1 }
}
func clear() {
    if t.hasMarkedText() { key(36) }
    t.string = ""
    t.setSelectedRange(NSRange(location: 0, length: 0))
}
for code in [4,38,40,37] { key(6); key(code) }
check("←↓↑→")
clear()
key(18,.maskShift); key(6); key(18,.maskShift)
key(44,.maskShift); key(6); key(44,.maskShift)
check("!！?？")
clear()
key(6); key(32); ctrl(38)
check("ず")
clear()
for code in [3,32,32,45,31,1,31,32,1,0] { key(code) }
wait(0.55)
check("風の操作",marked:true)
ctrl(45); check("封の操作",marked:true)
ctrl(35); check("風の操作",marked:true)
ctrl(5); check("ふうのそうさ",marked:true)
ctrl(5); check("")
clear()
key(0); key(32); ctrl(11); key(34); ctrl(38)
check("あいう")
clear()
key(0); key(34); key(32); ctrl(0); ctrl(3); ctrl(2); ctrl(14); ctrl(4); ctrl(46)
check("あ")
clear()
for code in [16,0,27,5,31] { key(code) }
ctrl(34); check("ヤーご",marked:true)
// Test the expanded range without assuming the user kept the sample dictionary entry.
ctrl(31); ctrl(40); check("ヤーゴ",marked:true)
key(6); key(40); check("ヤーゴ↑")
clear()
key(0); key(34); ctrl(11); key(43); ctrl(38); check("あ、い")
clear()
key(6); key(47); key(6); key(43); key(6); key(27); check("…‥〜")
clear()
let henkan = [4,14,45,40,0,45]
for code in henkan { key(code) }
check("へんかn", marked: true)
key(49); check("変換", marked: true)
key(36); check("変換")
clear()
for code in henkan { key(code) }
wait(0.55); check("変換", marked: true)
key(0); check("へんかな", marked: true)
clear()
for code in henkan { key(code) }
ctrl(40); check("ヘンカン", marked: true)
clear()
for code in henkan { key(code) }
key(36); check("へんかん")
clear()
for code in henkan + [45] { key(code) }
key(49); check("変換", marked: true)
key(36)
clear()
key(40); key(0); key(51); check("")
for code in henkan { key(code) }
key(49); key(51); check("へんか", marked: true)
key(51); check("へん", marked: true)
key(51); check("へ", marked: true)
key(51); check("")
for code in [1,4,0] { key(code) }
key(51); check("し", marked: true)
key(51); check("")
key(0); key(40); key(51); check("あ", marked: true)
key(40); key(0); ctrl(11); key(51); check("か", marked: true)
key(36)
clear()
for code in henkan { key(code) }
key(49); key(36); ctrl(44)
check("へんかん", marked:true)
ctrl(5); check("変換")
clear()
t.string = "前変換後"
t.setSelectedRange(NSRange(location:1,length:2))
key(104); key(104)
check("前変換後",marked:true)
ctrl(45); check("前返還後",marked:true)
ctrl(5); check("前変換後")
t.setSelectedRange(NSRange(location:1,length:2))
key(38,[.maskControl,.maskShift])
check("前変換後",marked:true)
ctrl(5); check("前変換後")
clear()
let ariga = [0,15,34,5,0]
for code in ariga { key(code) }
wait(0.6)
let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String:Any]] ?? []
let visible = windows.contains { row in
    guard row["kCGWindowOwnerName"] as? String == "Imemodoki",
          let frame = row["kCGWindowBounds"] as? [String:Any],
          let height = frame["Height"] as? Double else { return false }
    return height >= 68 && height <= 130
}
if !visible || t.string == "ありがとう" { print("FAIL prediction preview",visible,t.string); failures += 1 }
else { print("PASS prediction preview", t.string) }
key(48); check("ありがとう",marked:true)
ctrl(45); check("ありがと",marked:true)
ctrl(35); check("ありがとう",marked:true)
ctrl(5); check("ありが",marked:true)
key(17); key(31); key(32); check("ありがとう",marked:true)
clear()
for code in [45,34,4,31,45] { key(code) }
key(48); check("日本語",marked:true)
key(36); check("日本語")
ctrl(44); check("にほんご",marked:true)
clear()
for code in [34,46,14,46,31] { key(code) }
key(48); check("Imemodoki",marked:true)
key(36); check("Imemodoki")
clear()
for code in ariga { key(code) }
wait(0.55)
key(17); check("ありがt",marked:true)
key(31); key(32); check("ありがとう",marked:true)
key(36)
c.selectedKeyboardInputSource = old
wait(0.3)
exit(failures == 0 ? 0 : 1)
}
exit(1)
}
}}
app.run()
