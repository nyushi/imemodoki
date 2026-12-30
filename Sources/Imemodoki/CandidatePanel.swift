import InputMethodKit

@MainActor
final class CandidatePanel {
    static let pageSize = 7
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private var action: ((Int) -> Void)?

    init() {
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityLabel("変換候補")
    }

    func hide() {
        action = nil
        panel.orderOut(nil)
    }

    @objc private func choose(_ sender: NSButton) { action?(sender.tag) }

    func show(_ values: [String], index: Int, prefix: String, reading: String, suffix: String, anchor: NSRect, prediction: Bool = false,
              onSelect: @escaping (Int) -> Void) {
        let first = index / Self.pageSize * Self.pageSize
        let page = first..<min(first + Self.pageSize, values.count)
        let font = NSFont.systemFont(ofSize: 16)
        let width = min(380, max(prediction ? 242 : 206, (page.map {
            (values[$0] as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0) + 72))
        let height = CGFloat(page.count * 29 + 39)
        let view = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.material = .popover
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 11
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.5
        view.layer?.borderColor = NSColor.separatorColor.cgColor

        func label(_ text: String, _ frame: NSRect, _ size: CGFloat, _ color: NSColor) {
            let field = NSTextField(labelWithString: text)
            field.frame = frame
            field.font = .systemFont(ofSize: size, weight: .medium)
            field.textColor = color
            field.lineBreakMode = .byTruncatingTail
            view.addSubview(field)
        }
        // Keep the active reading visible even in clients that discard marked text styles.
        let context = NSMutableAttributedString()
        func append(_ string: String, active: Bool) {
            context.append(NSAttributedString(string: string, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: active ? .semibold : .regular),
                .foregroundColor: active ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .backgroundColor: active ? NSColor.controlAccentColor.withAlphaComponent(0.22) : NSColor.clear,
                .underlineStyle: active ? NSUnderlineStyle.thick.rawValue : 0,
                .underlineColor: NSColor.controlAccentColor
            ]))
        }
        let budget = Int((width - (prediction ? 136 : 88))/14)
        if prediction { append("予測  ", active: false) }
        let side = max(0, (budget-reading.count)/2)
        if side > 0 { append(String(prefix.suffix(side)), active: false) }
        append(reading.count > budget ? "…" + String(reading.suffix(budget-1)) : reading, active: true)
        if side > 0 { append(String(suffix.prefix(side)), active: false) }
        let title = NSTextField(labelWithAttributedString: context)
        title.frame = NSRect(x: 13, y: height-26, width: width-82, height: 20)
        view.addSubview(title)
        if prediction {
            label(index < 0 ? "Tab で選択" : "Return で確定", NSRect(x:width-94,y:height-23,width:90,height:16),12,.secondaryLabelColor)
        } else {
            label("\(index+1) / \(values.count)", NSRect(x: width-60,y: height-23,width: 56,height: 16), 12, .secondaryLabelColor)
        }
        for i in page {
            let y = height - 32 - CGFloat(i-first+1)*29
            let frame = NSRect(x: 5,y: y,width: width-10,height: 29)
            let selected = i == index
            if selected {
                let bg = NSView(frame: frame)
                bg.wantsLayer = true
                bg.layer?.backgroundColor = NSColor.selectedContentBackgroundColor.cgColor
                bg.layer?.cornerRadius = 6
                view.addSubview(bg)
            }
            label(prediction ? "↳" : String(i-first+1), NSRect(x: 15,y: y+6,width: 20,height: 17), 12,
                  selected ? .alternateSelectedControlTextColor : .secondaryLabelColor)
            label(values[i], NSRect(x: 38,y: y+3,width: width-50,height: 23), 16,
                  selected ? .alternateSelectedControlTextColor : .labelColor)
            let button = NSButton(title: "", target: self, action: #selector(choose(_:)))
            button.frame = frame
            button.isBordered = false
            button.tag = i
            button.setAccessibilityLabel(values[i])
            view.addSubview(button)
        }
        let point = anchor == .zero ? NSEvent.mouseLocation : anchor.origin
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let x = max(bounds.minX, min(point.x-8, bounds.maxX-width))
        let below = point.y-height-5
        let y = below >= bounds.minY ? below : min(bounds.maxY-height, point.y+anchor.height+5)
        panel.setAccessibilityLabel(prediction ? "予測候補" : "変換候補")
        action = onSelect
        panel.setFrame(NSRect(x:x,y:y,width:width,height:height), display:false)
        panel.contentView = view
        panel.orderFrontRegardless()
    }
}
