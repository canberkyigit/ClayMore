import AppKit

/// When the disk won't cooperate: notes that can't be read are never taken for blank ones, and what can't be saved is
/// kept, reported and tried again.
func safetyTests() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!)
    let notesDir = root.appendingPathComponent("notes")
    func mode(_ mode: Int, _ url: URL) { try! fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    func onDisk(_ id: UUID) -> String? { try? String(contentsOf: notesDir.appendingPathComponent(id.uuidString + ".txt"), encoding: .utf8) }

    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let content = window.contentView!
    let split = content.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let warning = content.subviews.compactMap { $0 as? SaveWarning }.first!
    let list = notes.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
    var store: Store { Store.shared }
    func id(_ title: String) -> UUID { store.notes.first { $0.title == title }!.id }
    func open(_ id: UUID) {
        list.selectRowIndexes(IndexSet(integer: store.notes.firstIndex { $0.id == id }!), byExtendingSelection: false)
        pump(0.1)
    }
    func type(_ s: String) { notes.textView.insertText(s, replacementRange: NSRange(location: 0, length: 0)) }
    pump()

    // A note that can't be read.
    let gift = id("Gift ideas"), trip = id("Trip to Lisbon"), file = store.noteURL(gift), text = onDisk(gift)!
    mode(0, file)
    open(gift)
    check("an unreadable note says so instead of looking blank", notes.unreadable && !notes.unreadableView.isHidden && !notes.textView.isEditable)
    notes.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    notes.flush()
    open(trip)
    store.finishWrites()
    mode(0o644, file)
    check("leaving it doesn't delete it", onDisk(gift) == text && store.notes.contains { $0.id == gift })
    check("the next note is as usual", !notes.unreadable && notes.unreadableView.isHidden && notes.textView.isEditable
          && notes.textView.string.hasPrefix("Trip to Lisbon"))
    mode(0, file)
    open(gift)
    check("trying again fails for as long as it does", !notes.readAgain() && notes.unreadable)
    notes.newNote()
    pump(0.1)
    check("a new note can be made from there", !notes.unreadable && notes.textView.string.isEmpty && store.notes.contains { $0.id == gift })
    open(gift)
    delegate.setSearch("gift")
    check("the search still finds its title", notes.hasMatch)
    delegate.setSearch("")
    mode(0o644, file)
    delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
    check("it's back by itself once it can be read", !notes.unreadable && notes.textView.string == text, notes.textView.string)

    // Deleting one goes through the archive, and leaves its file alone.
    open(trip)
    mode(0, file)
    list.selectRowIndexes(IndexSet(integer: store.notes.firstIndex { $0.id == gift }!), byExtendingSelection: false)
    pump(0.1)
    notes.deleteSelectedNote()
    store.finishWrites()
    mode(0o644, file)
    check("deleted, it's whole in the archive", store.archivedNotes.first?.note.id == gift && store.archivedNotes.first?.note.title == "Gift ideas" && onDisk(gift) == text)
    window.undoManager?.undo()
    pump(0.1)
    check("⌘Z brings it back whole", notes.textView.string == text)

    // A note whose file is gone.
    let reading = id("Reading list")
    open(trip)
    try! fm.moveItem(at: store.noteURL(reading), to: root.appendingPathComponent("away.txt"))
    open(reading)
    open(trip)
    check("a missing file isn't a blank note either", store.notes.contains { $0.id == reading })
    try! fm.moveItem(at: root.appendingPathComponent("away.txt"), to: store.noteURL(reading))
    notes.newNote()
    open(trip)
    check("a blank one still vanishes", !store.notes.contains { $0.title.isEmpty })

    // Saving fails.
    check("no warning while all is well", warning.isHidden)
    mode(0o555, notesDir)
    type("KAYIP OLMASIN ")
    pump(autosave)
    check("a failed save is reported", !warning.isHidden && warning.text.contains("can’t write"), warning.text)
    open(reading)
    open(trip)
    check("the text survives switching notes", notes.textView.string.hasPrefix("KAYIP OLMASIN Trip"))
    delegate.setSearch("olmasin")
    check("and can be found", notes.hasMatch)
    delegate.setSearch("")
    var asked = 0
    delegate.quitsUnsaved = { _ in asked += 1; return false }
    check("quitting asks first", delegate.applicationShouldTerminate(NSApp) == .terminateCancel && asked == 1)
    let other = try! Workspaces.shared.add(name: "Diğer")
    delegate.switchWorkspace(to: other)
    pump(0.1)
    check("nor does a workspace switch drop it", Workspaces.shared.current.isMain && window.attachedSheet != nil && notes.textView.string.hasPrefix("KAYIP"))
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    mode(0o755, notesDir)
    pump(4.5)
    check("it's saved by itself once it can be", onDisk(trip)?.hasPrefix("KAYIP OLMASIN Trip") == true && warning.isHidden)
    check("then quitting doesn't ask", delegate.applicationShouldTerminate(NSApp) == .terminateNow && asked == 1)

    // The board's file.
    let board = root.appendingPathComponent("board.json")
    mode(0o555, root)
    store.add("Kaydedilemeyen", to: 0)
    pump(0.5)
    check("a failed board save is reported too", !warning.isHidden)
    mode(0o755, root)
    warning.onRetry?()
    pump(0.2)
    check("Try Now saves it", warning.isHidden && (try? String(contentsOf: board, encoding: .utf8))?.contains("Kaydedilemeyen") == true)

    // Lists that can't be read when a workspace opens aren't written over.
    let dir = Workspaces.shared.folder(other.id)
    let writer = Store(workspace: other.id)
    writer.add("Eski görev", to: 0)
    writer.addNote(NoteMeta(title: "Eski not"), text: "Eski not\nmetin", at: 0)
    writer.finishWrites()
    let boardFile = dir.appendingPathComponent("board.json"), indexFile = dir.appendingPathComponent("notes.json")
    let oldBoard = try! Data(contentsOf: boardFile)
    mode(0, boardFile)
    mode(0, indexFile)
    delegate.switchWorkspace(to: other)
    pump(0.2)
    check("it says what couldn't be read", window.attachedSheet != nil && store.columns.allSatisfy(\.isEmpty))
    check("the notes are listed from their files", store.notes.contains { $0.title == "Eski not" })
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    check("until something is saved, the file stays where it is", fm.fileExists(atPath: boardFile.path))
    store.add("Yeni görev", to: 0)
    check("saving works", store.finishWrites() && Store(workspace: other.id).columns[0].map(\.title) == ["Yeni görev"])
    let aside = try! fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("board.unreadable-") }
    aside.forEach { mode(0o644, $0) }
    check("and the old board is kept", aside.count == 1 && (try? Data(contentsOf: aside[0])) == oldBoard, aside)
}
