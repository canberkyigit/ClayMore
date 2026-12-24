import AppKit

/// Single cards changing without a reload, Done clearing itself after a week, and tasks turning into notes.
func boardTests() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let board = BoardView(frame: NSRect(x: 0, y: 0, width: 700, height: 700))
    let notes = NotesView(frame: NSRect(x: 700, y: 0, width: 600, height: 700))
    window.contentView = NSView()
    window.contentView!.addSubview(board)
    window.contentView!.addSubview(notes)
    notes.onBoardChanged = { board.columns[$0].reload() }
    let store = Store.shared, undo = window.undoManager!
    let day = 86_400.0
    func ids() -> [[UUID]] { store.columns.map { $0.map(\.id) } }
    pump()

    // Every card on screen, against the store. A scroller coming or going changes the width, which is settled a turn later.
    func mismatch() -> String? {
        guard compare() != nil else { return nil }
        pump(0.05)
        return compare()
    }
    func compare() -> String? {
        for (c, column) in board.columns.enumerated() {
            let tasks = store.columns[c], table = column.table
            guard table.numberOfRows == tasks.count else { return "column \(c): \(table.numberOfRows) rows for \(tasks.count) tasks" }
            for (row, task) in tasks.enumerated() {
                guard let card = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CardView else { return "no card" }
                if card.task.id != task.id || card.task.title != task.title || card.task.detail != task.detail || card.isDone != (c == 2) {
                    return "column \(c) row \(row): shows \(card.task.title), should be \(task.title)"
                }
                let hidden = table.hiddenRowIndexes.contains(row)
                if hidden != (Search.isActive && !Search.matches(task.title, Images.strip(task.detail))) { return "column \(c) row \(row): hidden \(hidden)" }
                let height = CardView.measuredHeight(for: task, width: table.bounds.width)
                if !hidden && abs(table.rect(ofRow: row).height - height) > 0.5 { return "column \(c) row \(row): \(table.rect(ofRow: row).height) high, should be \(height)" }
            }
        }
        return nil
    }
    for i in 0..<30 { store.insert(TaskItem(title: "Görev \(i)" + (i % 4 == 0 ? " " + String(repeating: "uzun ", count: i) : ""), detail: i % 3 == 0 ? "- [ ] a\n- [x] b" : ""), column: i % 3, row: 0) }
    board.columns.forEach { $0.reload() }
    check("the board matches to begin with", mismatch() == nil, mismatch() as Any)

    // Random moves and edits, some while a search hides cards.
    var problem: String?
    for i in 0..<400 where problem == nil {
        if i % 100 == 50 { Search.set("gorev 1"); board.applySearch() }
        if i % 100 == 75 { Search.set(""); board.applySearch() }
        let from = Int.random(in: 0..<3)
        guard let task = store.columns[from].randomElement() else { continue }
        switch i % 5 {
        case 0:
            board.edit(column: from, row: store.locate(task.id)!.row)
            board.closeEditor()
        case 1:
            let (c, r) = store.locate(task.id)!
            _ = store.update(task.id, title: task.title, detail: task.detail + "\nsatır \(i)", priority: .low)
            board.columns[c].rowChanged(r)
        default:
            let to = Int.random(in: 0..<3)
            board.moveTask(task.id, to: to, row: Int.random(in: 0...store.columns[to].count))
        }
        if let m = mismatch() { problem = "step \(i): \(m)" }
    }
    Search.set("")
    board.applySearch()
    check("400 random moves and edits keep it matching", problem == nil && mismatch() == nil, problem ?? mismatch() as Any)
    check("nothing got lost", ids().joined().count == 38 && Set(ids().joined()).count == 38)
    let narrow = CardView.height(for: TaskItem(title: String(repeating: "uzun ", count: 20)), width: 150)
    check("kept heights go by width and text", { var t = TaskItem(title: String(repeating: "uzun ", count: 20))
        let wide = CardView.height(for: t, width: 600)
        let thin = CardView.height(for: t, width: 150)
        t.title = "kısa"
        return wide < thin && thin == narrow && CardView.height(for: t, width: 150) < thin }())

    // Done remembers since when.
    for c in 0..<3 { while !store.columns[c].isEmpty { store.remove(column: c, row: 0) } }
    let a = store.add("a", to: 0), b = store.add("b", to: 2)
    check("a task added to Done is dated", store.columns[2][0].done != nil && store.columns[0][0].done == nil)
    _ = store.move(a.id, to: 2, row: 0)
    check("so is one moved there", store.columns[2].allSatisfy { $0.done != nil })
    let since = store.columns[2][1].done
    _ = store.move(b.id, to: 2, row: 0)
    check("moving within Done keeps the date", store.columns[2][0].id == b.id && store.columns[2][0].done == since)
    _ = store.move(b.id, to: 1, row: 0)
    check("moving out forgets it", store.columns[1][0].done == nil)
    store.markDone([b.id])
    check("Mark all done sets it", store.columns[2].count == 2 && store.columns[2].allSatisfy { $0.done != nil })
    board.columns.forEach { $0.reload() }

    // A week.
    let now = Date()
    check("nothing goes before a week", store.archiveOldDone(now: now.addingTimeInterval(6.9 * day)) == 0 && store.columns[2].count == 2)
    let fresh = store.add("c", to: 0)
    store.insert(TaskItem(title: "eski todo", created: now.addingTimeInterval(-90 * day)), column: 0, row: 0)
    check("after a week they're archived", store.archiveOldDone(now: now.addingTimeInterval(7.1 * day)) == 2 && store.columns[2].isEmpty)
    check("in the archive, not as deleted", store.archive.prefix(2).allSatisfy { $0.deleted != true } && Set(store.archive.map(\.task.id)) == [a.id, b.id])
    check("the board shows it", board.columns[2].table.numberOfRows == 0)
    check("old tasks in other columns stay", store.columns[0].count == 2 && store.locate(fresh.id) != nil)
    store.restoreArchived(at: 0)
    check("a restored one gets a new week", store.columns[2].count == 1 && store.archiveOldDone() == 0)
    Store.archivesOldDone = false
    check("it can be turned off", store.archiveOldDone(now: now.addingTimeInterval(60 * day)) == 0 && store.columns[2].count == 1)
    Store.archivesOldDone = true

    // A board from before: no dates. The week starts now, and that's saved.
    let boardURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!).appendingPathComponent("board.json")
    store.finishWrites()
    try! Data(#"[[],[],[{"id":"\#(UUID())","title":"eski"}]]"#.utf8).write(to: boardURL)
    let old = Store(workspace: Workspace.mainID)
    check("undated tasks aren't archived right away", old.columns[2].count == 1 && old.archiveOldDone() == 0 && old.columns[2].count == 1)
    old.finishWrites()
    let again = Store(workspace: Workspace.mainID)
    check("their week starts with this version", again.columns[2].first?.done != nil
          && again.archiveOldDone(now: Date().addingTimeInterval(8 * day)) == 1)

    // Task → note, dropped on the list.
    let task = TaskItem(title: "Teklifi gönder", detail: "Fiyatları güncelle\n- [ ] ekle", priority: .high)
    store.insert(task, column: 1, row: 0)
    board.columns.forEach { $0.reload() }
    notes.textView.insertText("Yarım kalan not", replacementRange: NSRange(location: 0, length: 0))
    let unfinished = store.currentNoteID!
    let count = store.notes.count
    func drag(_ id: UUID, at p: NSPoint) -> FakeDrag {
        let d = FakeDrag([], at: notes.convert(p, to: nil))
        d.draggingPasteboard.clearContents()
        d.draggingPasteboard.setString(id.uuidString, forType: .claymoreTask)
        return d
    }
    let onList = drag(task.id, at: NSPoint(x: 100, y: 400)), onEditor = drag(task.id, at: NSPoint(x: 400, y: 400))
    check("the list takes a card", notes.draggingEntered(onList) == .move)
    check("the editor doesn't", notes.draggingUpdated(onEditor) == [] && !notes.performDragOperation(onEditor) && store.locate(task.id) != nil)
    check("the drop works", notes.performDragOperation(onList))
    pump()
    let made = store.currentNoteID!
    check("title, empty line, description", store.noteText(made) == "Teklifi gönder\n\nFiyatları güncelle\n- [ ] ekle" && notes.textView.plainText == store.noteText(made),
          store.noteText(made))
    check("it's in the list and open", store.notes.contains { $0.id == made && $0.title == "Teklifi gönder" } && store.notes.count == count + 1)
    check("the card is gone", store.locate(task.id) == nil && board.columns[1].table.numberOfRows == store.columns[1].count)
    check("the note that was open is saved", store.noteText(unfinished) == "Yarım kalan not")
    check("and back again it's the same task", { let p = Store.taskParts(fromNote: store.noteText(made))
        return p.title == task.title && p.detail == task.detail }())
    undo.undo()
    pump()
    let back = store.locate(task.id).map { store.columns[$0.column][$0.row] }
    check("⌘Z brings the card back whole", store.locate(task.id)?.column == 1 && back?.priority == .high && back?.detail == task.detail
          && board.columns[1].table.numberOfRows == store.columns[1].count)
    check("and takes the note away", !store.notes.contains { $0.id == made } && store.currentNoteID != made && !FileManager.default.fileExists(atPath: store.noteURL(made).path))

    notes.makeNote(fromTask: task.id)
    pump()
    let second = store.currentNoteID!
    notes.textView.insertText("\nsonradan", replacementRange: NSRange(location: (notes.textView.string as NSString).length, length: 0))
    pump(autosave)
    while store.locate(task.id) == nil && undo.canUndo { undo.undo(); pump(0.1) }
    check("no undo loses the task or a note's text", store.locate(task.id) != nil || store.noteText(second).contains("sonradan"))
    let bare = TaskItem(title: "Sadece başlık")
    store.insert(bare, column: 0, row: 0)
    notes.makeNote(fromTask: bare.id)
    check("no description: just the title", store.noteText(store.currentNoteID!) == "Sadece başlık")
    let blank = TaskItem(title: "")
    store.insert(blank, column: 0, row: 0)
    check("an empty task isn't turned into an empty note", !notes.makeNote(fromTask: blank.id) && store.locate(blank.id) != nil)
    check("a task that's gone is ignored", !notes.makeNote(fromTask: UUID()))
}
