import AppKit

/// The archive: deleted notes go there first, come back from it, and are gone for good once deleted there.
func archiveTests() {
    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let root = window.contentView!
    let split = root.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let button = root.subviews.compactMap { $0 as? ArchiveButton }.first
    let store = Store.shared
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!)
    let noteList = notes.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
    func archive() -> ArchiveView? { root.subviews.compactMap { $0 as? ArchiveView }.first }
    func open(_ title: String) {
        noteList.selectRowIndexes(IndexSet(integer: store.notes.firstIndex { $0.title == title }!), byExtendingSelection: false)
        pump()
    }
    func onDisk(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: store.noteURL(id).path) }
    func answer(_ response: NSApplication.ModalResponse) {
        pump(0.3)
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: response) }
        pump(0.5)
    }
    pump()

    check("the button is at the top right", button.map { $0.frame.maxX == root.bounds.maxX - 12 && $0.frame.minY > root.bounds.maxY - Theme.topInset } == true,
          button?.frame as Any)

    // Deleting a note with an edit that isn't saved yet.
    open("Gift ideas")
    let gift = store.currentNoteID!
    notes.textView.insertText("YENİ ", replacementRange: NSRange(location: 0, length: 0))
    notes.deleteSelectedNote()
    pump()
    check("a deleted note moves to the archive", store.archivedNotes.map(\.note.id) == [gift] && !store.notes.contains { $0.id == gift })
    check("with its latest text and title", store.noteText(gift).hasPrefix("YENİ Gift ideas") && store.archivedNotes[0].note.title == "YENİ Gift ideas",
          store.archivedNotes)
    open("Trip to Lisbon")
    let trip = store.currentNoteID!
    notes.deleteSelectedNote()
    pump()
    let saved = try? JSONDecoder().decode([ArchivedNote].self, from: Data(contentsOf: dir.appendingPathComponent("archived-notes.json")))
    check("the archive is saved, newest first", saved?.map(\.note.id) == [trip, gift], saved as Any)

    // A blank note isn't worth keeping.
    notes.newNote()
    notes.newNote()
    open("Reading list")
    check("blank notes skip the archive", store.archivedNotes.count == 2)

    button?.performClick(nil)
    pump(0.4)
    guard let view = archive() else { check("the button opens the archive", false); return }
    check("the button opens the archive", view.list.numberOfRows == 2 && button?.isOpen == true && split.isHidden)
    let shown = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? EditorTextView }.first
    check("it shows the selected note", shown?.string.contains("Lisbon") == true && shown?.isEditable == false, shown?.string as Any)
    delegate.setSearch("kahve")
    check("search filters the archive", view.list.numberOfRows == 1)
    delegate.setSearch("")

    // Restore the second one.
    view.list.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    view.restoreSelected()
    check("Restore puts the note back", store.notes.contains { $0.id == gift } && store.archivedNotes.map(\.note.id) == [trip]
          && noteList.numberOfRows == store.notes.count && view.list.numberOfRows == 1)

    view.deleteSelected()
    answer(.alertSecondButtonReturn)
    check("Cancel keeps the note", store.archivedNotes.count == 1 && onDisk(trip))
    view.deleteSelected()
    answer(.alertFirstButtonReturn)
    check("deleting here is permanent", store.archivedNotes.isEmpty && !store.notes.contains { $0.id == trip } && !onDisk(trip))
    check("nothing else is deleted", onDisk(gift) && store.notes.allSatisfy { $0.title.isEmpty || onDisk($0.id) })
    window.undoManager?.undo() // the undo of a note that's gone, or already back
    window.undoManager?.undo()
    pump()
    check("⌘Z can't duplicate or revive it", store.notes.filter { $0.id == gift }.count == 1 && !store.notes.contains { $0.id == trip })

    // Tasks share the screen.
    store.archiveDone()
    view.show(.tasks)
    check("archived tasks are in their own tab", view.list.numberOfRows == 2)
    view.restoreSelected()
    check("a task goes back to Done", store.columns[2].count == 1 && view.list.numberOfRows == 1)

    // Deleted tasks come here too, and go back to their own column.
    let board = split.subviews.compactMap { $0 as? BoardView }.first!
    let row = store.columns[0].firstIndex { $0.title == "Renew passport" }!, before = store.columns[0].map(\.id)
    let passport = store.columns[0][row].id
    board.delete(column: 0, row: row)
    check("a deleted task moves to the archive", store.archive.first?.task.id == passport && store.archive.first?.deleted == true
          && store.columns[0].count == before.count - 1 && board.columns[0].table.numberOfRows == before.count - 1 && view.list.numberOfRows == 2)
    window.undoManager?.undo()
    check("⌘Z puts it back in place", store.columns[0].map(\.id) == before && store.archive.count == 1
          && board.columns[0].table.numberOfRows == before.count)
    board.delete(column: 0, row: row)
    view.show(.tasks)
    view.restoreSelected()
    check("Restore puts it back in its own column", store.columns[0].first?.id == passport && board.columns[0].table.numberOfRows == before.count)
    window.undoManager?.undo()
    check("⌘Z after Restore doesn't duplicate it", store.columns.joined().filter { $0.id == passport }.count == 1)
    let old = try? JSONDecoder().decode([ArchivedTask].self, from: Data(#"[{"task":{"id":"\#(UUID())","title":"x"},"archived":1}]"#.utf8))
    check("archives from earlier versions still load", old?.count == 1)

    view.close()
    check("closing returns to the note at once", !split.isHidden && window.firstResponder === notes.textView)
    pump(0.4)
    check("the archive is gone", archive() == nil && button?.isOpen == false)

    // Undo right after deleting, from the note list.
    open("Reading list")
    let reading = store.currentNoteID!, index = store.notes.firstIndex { $0.id == reading }!
    notes.deleteSelectedNote()
    pump()
    window.undoManager?.undo()
    pump()
    check("⌘Z takes the note back out of the archive", store.notes.firstIndex { $0.id == reading } == index && store.archivedNotes.isEmpty
          && store.currentNoteID == reading && notes.textView.string.contains("Pragmatic"))
    button?.performClick(nil)
    delegate.newTask(nil)
    pump(0.6)
    check("a command closes the archive first", archive() == nil && !split.isHidden)
}
