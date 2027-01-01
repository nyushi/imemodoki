import InputMethodKit

// Own only the marked span created by this recording. A selection must survive Escape.
@MainActor final class VoiceComposition {
    private let client: IMKTextInput
    private let initial: NSRange
    private let current = NSRange(location: NSNotFound, length: 0)
    private var marked: NSRange?
    private var last = ""
    private let inline: Bool
    private var finished = false
    init(_ client: IMKTextInput, inline: Bool = false) {
        self.inline = inline
        self.client = client
        initial = client.selectedRange()
    }

    var hasTarget: Bool { initial.location != NSNotFound && initial.location >= 0 }
    var unchanged: Bool { client.selectedRange() == initial }

    var isCurrentSelection: Bool {
        guard !finished else { return false }
        if let marked {
            return ownsMark && client.selectedRange() == NSRange(location: NSMaxRange(marked), length: 0)
        }
        return client.selectedRange() == initial
    }


    private var ownsMark: Bool {
        guard let marked, client.markedRange() == marked else { return false }
        var actual = current
        if let value = client.string(from: marked, actualRange: &actual), actual == marked {
            return value == last
        }
        return true
    }

    func preview(_ value: String) {
        // A client can report stale marked ranges for asynchronous speech updates.
        // By default keep all partials in the HUD and touch the document just once.
        guard inline, !finished, !value.isEmpty, value != last, initial.length == 0, initial.location != NSNotFound else { return }
        if let marked {
            guard ownsMark, client.selectedRange() == NSRange(location: NSMaxRange(marked), length: 0) else { return }
        } else {
            let existing = client.markedRange()
            guard client.selectedRange() == initial, existing.location == NSNotFound || existing.length == 0 else { return }
        }
        let end = NSRange(location: value.utf16.count, length: 0)
        client.setMarkedText(value, selectionRange: end, replacementRange: current)
        let span = client.markedRange()
        if span.location != NSNotFound, span.length > 0 {
            marked = span
            last = value
        }
    }

    func discard() {
        finished = true
        guard ownsMark else { return }
        marked = nil
        client.insertText("", replacementRange: current)
    }

    @discardableResult func commit(_ value: String) -> Bool {
        guard !finished, hasTarget else { return false }
        finished = true
        if let marked {
            guard ownsMark else { return false }
            guard client.selectedRange() == NSRange(location: NSMaxRange(marked), length: 0) else {
                discard()
                return false
            }
        } else {
            guard client.selectedRange() == initial else { return false }
        }
        marked = nil
        client.insertText(value, replacementRange: current)
        return true
    }
}
