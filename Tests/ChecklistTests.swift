import AppKit

/// Checklists: which lines count, ticking them with a click in notes and descriptions, and the count on cards.
func checklistTests() {
    func progress(_ s: String) -> String { Checklist.progress(in: s).map { "\($0.done)/\($0.total)" } ?? "none" }
    check("all kinds of markers count", progress("- [ ] a\n-[x] b\n* [X] c\n  • [ ] d\n1. [x] e\n2) [ ] f\n[ ] g") == "3/7", progress("- [ ] a\n-[x] b\n* [X] c\n  • [ ] d\n1. [x] e\n2) [ ] f\n[ ] g"))
    check("links and other brackets don't", progress("[x](https://a.b)\n- [x](u)\ntext [ ] here\n- [y] z\n- []\narr[x] = 1") == "none")
    check("a box with nothing after it does", progress("- [ ]\n- [x]") == "1/2")
    check("no text, no list", progress("") == "none" && progress("just text") == "none")

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let board = BoardView(frame: NSRect(x: 0, y: 0, width: 700, height: 700))
    let notes = NotesView(frame: NSRect(x: 700, y: 0, width: 600, height: 700))
    window.contentView = NSView()
    window.contentView!.addSubview(board)
    window.contentView!.addSubview(notes)
    let tv = notes.textView, store = Store.shared, undo = window.undoManager!

    /// A point on the box of the line holding `s`.
    func boxPoint(_ s: String, in tv: EditorTextView, offset: Int = 1) -> NSPoint {
        let text = tv.string as NSString
        let line = text.lineRange(for: text.range(of: s))
        let box = text.range(of: "[", range: line).location
        let rect = tv.window!.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: box + offset, length: 1), actualRange: nil))
        let r = tv.convert(rect, from: nil)
        return NSPoint(x: r.midX, y: r.midY)
    }
    func click(_ p: NSPoint, in tv: EditorTextView, flags: NSEvent.ModifierFlags = []) {
        let at = tv.convert(p, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false) // for when the text view tracks the mouse itself
        tv.mouseDown(with: event(.leftMouseDown))
        while NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) != nil {}
    }
    func struck(_ s: String) -> Bool {
        let r = (tv.string as NSString).range(of: s)
        return tv.textStorage!.attribute(.strikethroughStyle, at: r.location, effectiveRange: nil) != nil
    }

    pump()
    let text = "Alışveriş\n- [ ] süt\n- [x] ekmek\n1. [ ] yumurta\nson satır"
    tv.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    pump(autosave)
    check("what's done is struck out", struck("ekmek") && !struck("süt") && !struck("son") && !struck("Alışveriş"))
    tv.setSelectedRange(NSRange(location: 4, length: 0))

    click(boxPoint("süt", in: tv), in: tv)
    check("a click ticks the box", tv.string == text.replacingOccurrences(of: "[ ] süt", with: "[x] süt"), tv.string)
    check("at once struck out", struck("süt"))
    check("the cursor stays put", tv.selectedRange() == NSRange(location: 4, length: 0), tv.selectedRange())
    pump(autosave)
    check("it's saved", store.noteText(store.currentNoteID!) == tv.string)
    click(boxPoint("süt", in: tv, offset: 0), in: tv)
    check("another click unticks it", tv.string == text && !struck("süt"), tv.string)
    click(boxPoint("yumurta", in: tv), in: tv)
    check("numbered lines work too", tv.string.contains("1. [x] yumurta"))
    pump(0.1)
    undo.undo()
    check("⌘Z unticks it", tv.string == text, tv.string)

    let word = (tv.string as NSString).range(of: "ekmek").location
    let r = tv.convert(window.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: word + 2, length: 1), actualRange: nil)), from: nil)
    check("the text next to it isn't the box", !tv.toggleChecklistItem(at: NSPoint(x: r.midX, y: r.midY)) && tv.string == text)
    check("nor is the empty space below", !tv.toggleChecklistItem(at: NSPoint(x: 20, y: 500)) && tv.string == text)
    click(boxPoint("süt", in: tv), in: tv, flags: .shift)
    check("⇧-click still selects", tv.string == text)

    // Un-listing a line drops its style; typing on doesn't inherit it.
    let box = (tv.string as NSString).range(of: "- [x] ")
    tv.insertText("", replacementRange: box)
    pump(autosave)
    check("a line that's no longer a list loses the style", !struck("ekmek")
          && tv.textStorage!.attribute(.foregroundColor, at: (tv.string as NSString).range(of: "ekmek").location, effectiveRange: nil) as? NSColor == .labelColor)
    tv.insertText("\n- [x] bitti", replacementRange: NSRange(location: (tv.string as NSString).length, length: 0))
    pump(autosave)
    tv.insertText("\nyeni", replacementRange: NSRange(location: (tv.string as NSString).length, length: 0))
    pump(autosave)
    check("the next line isn't struck out", struck("bitti") && !struck("yeni"))
    let id = store.currentNoteID!
    notes.newNote()
    delegateOpen(notes, id)
    pump(0.3)
    check("a reopened note is styled", struck("bitti") && !struck("yeni"))

    // On cards.
    let plain = TaskItem(title: "Liste", detail: "açıklama"), list = TaskItem(title: "Liste", detail: "açıklama\n- [ ] a\n- [x] b")
    let sameText = TaskItem(title: "Liste", detail: "açıklama\n- ( ) a\n- (x) b")
    check("a card makes room for the count", CardView.height(for: list, width: 200) > CardView.height(for: sameText, width: 200)
          && CardView.height(for: plain, width: 200) < CardView.height(for: list, width: 200))
    // The task editor, in a window of its own: a popover needs one that's on screen.
    let editor = TaskEditor(task: list, focusDetail: true)
    var committed = ""
    editor.onCommit = { _, _, detail, _ in committed = detail }
    let editorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
    editorWindow.contentView = NSView()
    editorWindow.contentView!.addSubview(editor.view)
    pump()
    let detail = editor.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? EditorTextView }.first!
    check("a description's box ticks as well", detail.toggleChecklistItem(at: boxPoint("] a", in: detail)) && detail.string == "açıklama\n- [x] a\n- [x] b", detail.string)
    editor.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
    check("and is saved with it", committed == "açıklama\n- [x] a\n- [x] b", committed)
    store.insert(TaskItem(title: "Liste", detail: committed), column: 0, row: 0)
    board.columns[0].reload()

    // Huge lines and notes stay quick.
    let big = String(repeating: "- [ ] madde\n", count: 20_000)
    tv.string = big
    let start = CACurrentMediaTime()
    _ = tv.toggleChecklistItem(at: NSPoint(x: 40, y: 20))
    check("ticking in a 20,000-line list is quick", CACurrentMediaTime() - start < 0.25, CACurrentMediaTime() - start)
}

private func delegateOpen(_ notes: NotesView, _ id: UUID) {
    let list = notes.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
    list.selectRowIndexes(IndexSet(integer: Store.shared.notes.firstIndex { $0.id == id }!), byExtendingSelection: false)
}
