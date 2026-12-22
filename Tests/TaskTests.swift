import AppKit

/// Images on tasks, and turning lines of a note into tasks.
func taskTests() {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("ClayMoreTasks-\(UUID().uuidString)")
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let photo = dir.appendingPathComponent("bug.png")
    try! rep.representation(using: .png, properties: [:])!.write(to: photo)

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let board = BoardView(frame: NSRect(x: 0, y: 0, width: 700, height: 700))
    let notes = NotesView(frame: NSRect(x: 700, y: 0, width: 600, height: 700))
    window.contentView = NSView()
    window.contentView!.addSubview(board)
    window.contentView!.addSubview(notes)
    let store = Store.shared, todo = board.columns[0], undo = window.undoManager!
    var handedOn: [URL] = []
    board.onDropFiles = { handedOn += $0 }
    pump()

    func overCard(_ row: Int) -> NSPoint {
        let r = todo.table.rect(ofRow: row)
        return todo.table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
    }
    // Drop on the second card.
    let id = store.columns[0][1].id, plain = todo.table.rect(ofRow: 1).height
    let drag = FakeDrag([photo], at: overCard(1))
    check("a card accepts an image", todo.tableView(todo.table, validateDrop: drag, proposedRow: 0, proposedDropOperation: .above) == .copy)
    check("the drop lands on it", todo.tableView(todo.table, acceptDrop: drag, row: 1, dropOperation: .on))
    var names = Images.names(in: store.columns[0][1].detail)
    check("the image is on that task", names.count == 1 && store.columns[0][1].id == id && fm.fileExists(atPath: store.imageURL(names[0]).path)
          && store.columns[0].filter { !Images.names(in: $0.detail).isEmpty }.count == 1, store.columns[0].map(\.detail))
    check("the card makes room for it", todo.table.rect(ofRow: 1).height > plain + 90, todo.table.rect(ofRow: 1).height)
    var loaded = false
    _ = Thumbnails.image(names[0]) { loaded = true }
    pump(0.5)
    check("the preview loads", loaded && Thumbnails.image(names[0]) {} != nil)

    // ⌘V on the selected card.
    let pb = NSPasteboard(name: .init("ClayMoreTaskTests"))
    pb.clearContents()
    pb.setData(try! Data(contentsOf: photo), forType: .png)
    todo.table.deselectAll(nil)
    check("pasting needs a selected card", !todo.pasteImages(from: pb))
    todo.select(row: 1, focus: false)
    check("a copied image pastes onto the card", todo.pasteImages(from: pb) && Images.names(in: store.columns[0][1].detail).count == 2)
    undo.undo()
    check("⌘Z takes it off again", Images.names(in: store.columns[0][1].detail) == names)

    // The editor shows it and doesn't lose it.
    let before = store.columns[0][1]
    let editor = TaskEditor(task: before, focusDetail: false)
    editor.loadView()
    let text = editor.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? EditorTextView }.first!
    check("the task editor shows the image, with room for it", text.string == "\u{FFFC}" && editor.view.frame.height > 400, editor.view.frame)
    var committed = ""
    editor.onCommit = { _, _, detail, _ in committed = detail }
    text.onDropFiles?([photo], nil)
    editor.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
    names = Images.names(in: committed)
    check("an image can be added there too", names.count == 2 && committed.hasPrefix(before.detail), committed)
    check("search doesn't match image names", { Search.set(String(names[0].prefix(8))); board.applySearch()
        defer { Search.set(""); board.applySearch() }
        return board.columns.allSatisfy { $0.firstVisibleRow == nil } }())

    // Other files, and the empty part of a column.
    let file = dir.appendingPathComponent("log.txt")
    try! Data("x".utf8).write(to: file)
    _ = todo.tableView(todo.table, acceptDrop: FakeDrag([file]), row: 0, dropOperation: .on)
    check("other files still open as notes", handedOn.map(\.lastPathComponent) == ["log.txt"], handedOn)
    let count = store.columns[2].count
    board.dropFiles([photo], on: nil, column: 2)
    check("an image on empty space becomes a new card", store.columns[2].count == count + 1 && !Images.names(in: store.columns[2][0].detail).isEmpty)

    // Lines → tasks.
    let ref = Images.reference(names[0])
    let long = String(repeating: "uzun ", count: 40) + "son"
    let made = Store.tasks(fromLines: "Arenada mouse saklansın\n\n- [ ] Varilleri kaldır\n\(ref)\n   \n\(long)\n")
    check("each line is a task, blank ones aren't", made.map(\.title) == ["Arenada mouse saklansın", "Varilleri kaldır", long], made.map(\.title))
    check("an image goes with the line above", made.map(\.detail) == ["", ref, ""], made.map(\.detail))
    let todoBefore = store.columns[0].map(\.id)
    notes.onCreateTasks = { board.createTasks($0) }
    let tv = notes.textView
    tv.insertText("Bir\nİki\nÜç", replacementRange: tv.selectedRange())
    tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
    let click = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    let menu = notes.textView(tv, menu: NSMenu(), for: click, at: 0)
    check("the menu says how many", menu?.items.contains { $0.title == "Create 3 Tasks, One per Line" } == true, menu?.items.map(\.title) as Any)
    pump(0.1)
    notes.createTasksFromLines()
    check("they land on top of Todo in order", store.columns[0].prefix(3).map(\.title) == ["Bir", "İki", "Üç"]
          && todo.table.numberOfRows == todoBefore.count + 3)
    check("the note keeps its text", tv.string == "Bir\nİki\nÜç")
    pump(0.1)
    undo.undo()
    check("one ⌘Z removes them all", store.columns[0].map(\.id) == todoBefore, store.columns[0].map(\.title))
    check("a long first line isn't cut in a task", Store.taskParts(fromNote: long + "\nx").title == long)
}
