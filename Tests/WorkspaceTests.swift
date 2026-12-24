import AppKit

/// Workspaces keep everything apart, nothing unsaved is lost or misplaced by a switch, and "Mark all done".
func workspaceTests() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!)
    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let content = window.contentView!
    let split = content.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let board = split.subviews.compactMap { $0 as? BoardView }.first!
    let button = content.subviews.compactMap { $0 as? WorkspaceButton }.first!
    let archiveButton = content.subviews.compactMap { $0 as? ArchiveButton }.first!
    let noteList = notes.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
    let spaces = Workspaces.shared
    let main = spaces.current
    var store: Store { Store.shared }
    func titles() -> Set<String> { Set(store.notes.map(\.title).filter { !$0.isEmpty }) }
    func open(_ title: String) {
        noteList.selectRowIndexes(IndexSet(integer: store.notes.firstIndex { $0.title == title }!), byExtendingSelection: false)
        pump()
    }
    func type(_ s: String) { notes.textView.insertText(s, replacementRange: notes.textView.selectedRange()) }
    func savedBoard(_ id: String) -> [[TaskItem]] {
        (try? JSONDecoder().decode([[TaskItem]].self, from: Data(contentsOf: spaces.folder(id).appendingPathComponent("board.json")))) ?? []
    }
    pump()

    // Data from before workspaces.
    let oldTitles = titles(), oldBoard = store.columns.map { $0.map(\.id) }
    check("existing data is the first workspace", main.isMain && spaces.all.count == 1 && spaces.folder(main.id).path == root.path
          && oldTitles.count == 6 && oldBoard.joined().count == 8)
    check("the button is left of the archive's", button.name == "Main" && button.frame.maxX < archiveButton.frame.minX
          && button.frame.minY == archiveButton.frame.minY, button.frame)

    // Names.
    check("blank and taken names are refused", spaces.validName("  ") == nil && spaces.validName(" main ") == nil && spaces.validName(" İş ") == "İş")
    let work = try! spaces.add(name: "İş")
    check("the prompt won't take one either", { let p = WorkspaceNamePrompt(renaming: nil)
        p.field.stringValue = "iş"
        p.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let taken = p.alert.buttons[0].isEnabled
        p.field.stringValue = "Ev"
        p.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        return !taken && p.alert.buttons[0].isEnabled }())

    // Switching with everything unsaved: a note, the add field, a deletion, a search, the archive.
    notes.newNote()
    type("Şahsi not\nkaydedilmedi")
    let personal = store.currentNoteID!
    let deleted = store.columns[0][3].id
    board.delete(column: 0, row: 3)
    board.columns[1].addField.stringValue = "yarım"
    delegate.setSearch("passport")
    delegate.toggleArchive(nil)
    pump(0.3)
    delegate.switchWorkspace(to: work)
    pump()
    let mainNote = root.appendingPathComponent("notes/\(personal.uuidString).txt")
    check("the unsaved note went where it belongs", (try? String(contentsOf: mainNote, encoding: .utf8)) == "Şahsi not\nkaydedilmedi")
    check("the new one is empty", titles().isEmpty && store.columns.allSatisfy(\.isEmpty) && store.archive.isEmpty && store.archivedNotes.isEmpty
          && notes.textView.string.isEmpty && board.columns.allSatisfy { $0.table.numberOfRows == 0 })
    check("search and archive are closed", !Search.isActive && !archiveButton.isOpen && !split.isHidden
          && !content.subviews.contains { $0 is ArchiveView })
    check("unadded text doesn't come along", board.columns[1].addField.stringValue.isEmpty)
    check("the button shows it", button.name == "İş" && button.frame.maxX == archiveButton.frame.minX - 8)
    check("nothing to undo", window.undoManager?.canUndo == false)

    // Work in the second one.
    type("İş notu\ntoplantı")
    store.add("Rapor yaz", to: 0)
    board.columns[0].reload()
    pump(autosave)
    delegate.setSearch("Lisbon")
    check("search doesn't reach the other one", !notes.hasMatch && !board.hasMatch)
    delegate.switchWorkspace(to: main)
    pump()
    check("back: everything is as it was", titles() == oldTitles.union(["Şahsi not"]) && store.columns[0].count == 3
          && store.archive.map(\.task.id) == [deleted] && board.columns[0].table.numberOfRows == 3, titles())
    check("and the unadded text", board.columns[1].addField.stringValue == "yarım")
    window.undoManager?.undo()
    check("⌘Z does nothing", store.columns[0].count == 3 && store.archive.count == 1)
    delegate.setSearch("toplantı")
    check("nothing leaked here", !notes.hasMatch)
    delegate.setSearch("")

    // With the task editor open.
    board.edit(column: 0, row: 0)
    pump()
    let editor = NSApp.windows.compactMap { $0.contentViewController as? TaskEditor }.first
    editor?.view.subviews.compactMap { $0 as? NSTextField }.first?.stringValue = "Plan sprint review!"
    delegate.switchWorkspace(to: work)
    pump()
    check("a task being edited is saved where it belongs", editor != nil && savedBoard(main.id).first?.first?.title == "Plan sprint review!"
          && store.columns[0].map(\.title) == ["Rapor yaz"], (editor as Any, savedBoard(main.id).first?.map(\.title) as Any))
    delegate.switchWorkspace(to: main)
    pump()

    // A search typed before the notes have been read fills in by itself.
    store.prepareSearch(after: 0.1)
    delegate.setSearch("fabrica")
    let early = notes.hasMatch
    pump(0.5)
    check("an early search completes once the notes are read", notes.hasMatch && !store.isPreparingSearch, early)
    store.prepareSearch(after: 5)
    _ = delegate.control(NSControl(), textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    check("↩ doesn't have to wait for that", notes.textView.string.contains("Lisbon"))
    delegate.setSearch("")

    // Menu.
    let menu = NSMenu()
    delegate.menuNeedsUpdate(menu)
    check("the menu lists them with shortcuts", menu.items.prefix(2).map(\.title) == ["Main", "İş"] && menu.items.prefix(2).map(\.keyEquivalent) == ["1", "2"]
          && menu.items[0].state == .on && menu.items[1].state == .off)
    check("Main can't be deleted", !menu.items.contains { $0.title.hasPrefix("Delete") })
    let bar = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Workspace" }
    check("it's in the menu bar too", bar?.delegate === delegate)

    // Moving a note with an image, and the open one with an unsaved edit.
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let image = try! store.addImage(rep.representation(using: .png, properties: [:])!, extension: "png")
    open("Gift ideas")
    let gift = store.currentNoteID!
    notes.textView.setSelectedRange(NSRange(location: 0, length: 0))
    notes.insertImages([image])
    type("ek ")
    let giftText = notes.textView.plainText
    notes.move(gift, to: work)
    pump()
    check("a moved note leaves", !store.notes.contains { $0.id == gift } && store.currentNoteID != gift && store.archivedNotes.isEmpty
          && !fm.fileExists(atPath: store.noteURL(gift).path))
    let row = store.columns[0].firstIndex { $0.title == "Renew passport" }!
    var passport = store.columns[0][row]
    passport.detail = Images.reference(image)
    _ = store.update(passport.id, title: passport.title, detail: passport.detail, priority: passport.priority)
    board.move(column: 0, row: row, to: work)
    check("so does a moved task", store.locate(passport.id) == nil && board.columns[0].table.numberOfRows == 2 && store.archive.count == 1)
    delegate.switchWorkspace(to: work)
    pump()
    let arrived = store.columns[0].first
    check("the note arrives whole", store.noteText(gift) == giftText && giftText.contains(image) && titles() == ["İş notu", store.notes.first { $0.id == gift }?.title ?? ""],
          titles())
    check("the task too", arrived?.id == passport.id && arrived?.priority == .medium && arrived?.detail == passport.detail && store.columns[0].count == 2)
    check("with the image", fm.fileExists(atPath: store.imageURL(image).path) && store.imageURL(image).path.contains(work.id))

    // A move that can't be written must not lose the note.
    let blocked = try! spaces.add(name: "Blocked")
    try! fm.createDirectory(at: root.appendingPathComponent("workspaces"), withIntermediateDirectories: true)
    try! Data().write(to: spaces.folder(blocked.id)) // a file where its folder should be
    notes.move(gift, to: blocked)
    pump(0.3)
    check("a failed move keeps the note", store.notes.contains { $0.id == gift } && store.noteText(gift) == giftText && window.attachedSheet != nil)
    delegate.switchWorkspace(to: main)
    check("no switching under a sheet", spaces.current.id == work.id)
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    pump(0.4)

    // Mark all done.
    delegate.switchWorkspace(to: main)
    pump()
    let mark = board.columns[2].subviews.compactMap { $0 as? NSButton }.first!
    let before = store.columns.map { $0.map(\.id) }
    check("Mark all done is offered", !mark.isHidden && mark.frame.minX > 60 && mark.frame.maxX <= board.columns[2].bounds.width - 40)
    mark.performClick(nil)
    check("it moves everything to Done", store.columns[0].isEmpty && store.columns[1].isEmpty
          && store.columns[2].map(\.id) == before[1] + before[0] + before[2] && board.columns[2].table.numberOfRows == before.joined().count)
    check("then there's nothing to mark", mark.isHidden)
    pump(0.1)
    window.undoManager?.undo()
    check("one ⌘Z puts them back in place", store.columns.map { $0.map(\.id) } == before && !mark.isHidden, store.columns.map { $0.map(\.title) })
    delegate.setSearch("dentist")
    mark.performClick(nil)
    delegate.setSearch("")
    check("a search limits it to what's shown", store.columns[2].count == before[2].count + 1 && store.columns[2][0].title == "Call the dentist")
    pump(0.1)
    window.undoManager?.undo()
    check("⌘Z then too", store.columns.map { $0.map(\.id) } == before)

    // Renaming, deleting, and what the next launch finds.
    try! spaces.renameCurrent(to: "Şahsi")
    delegate.switchWorkspace(to: work)
    struct Saved: Decodable { var current: String; var items: [Workspace] }
    let saved = try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: root.appendingPathComponent("workspaces.json")))
    check("the next launch opens the last one", saved?.current == work.id && saved?.items.map(\.name) == ["Şahsi", "İş", "Blocked"], saved as Any)
    var trashed: [String] = []
    spaces.moveToTrash = { trashed.append($0.lastPathComponent); try fm.removeItem(at: $0) }
    try! spaces.delete(work)
    check("the open one can't be deleted under itself", trashed.isEmpty && spaces.all.count == 3)
    delegate.deleteWorkspace(nil)
    pump(0.3)
    if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
    pump(0.6)
    check("deleting goes back to the first", trashed == [work.id] && spaces.current.isMain && spaces.all.map(\.name) == ["Şahsi", "Blocked"] && button.name == "Şahsi",
          (trashed, spaces.all))
    check("which is untouched", store.columns.map { $0.map(\.id) } == before && titles().count == 6, titles())
}

/// A list that can't be read: the folders in workspaces/ are still offered. Runs on its own, as the list loads once.
func workspaceRecoveryTests() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!)
    let id = UUID().uuidString
    let notesDir = root.appendingPathComponent("workspaces/\(id)/notes")
    try! fm.createDirectory(at: notesDir, withIntermediateDirectories: true)
    let note = NoteMeta(title: "Kurtarıldı")
    try! Data("Kurtarıldı".utf8).write(to: notesDir.appendingPathComponent("\(note.id.uuidString).txt"))
    try! JSONEncoder().encode([note]).write(to: root.appendingPathComponent("workspaces/\(id)/notes.json"))
    try! Data("{broken".utf8).write(to: root.appendingPathComponent("workspaces.json"))
    let spaces = Workspaces.shared
    check("an unreadable list falls back to the folders", spaces.current.isMain && spaces.all.map(\.id) == ["main", id], spaces.all)
    check("a copy of it is kept", (try? fm.contentsOfDirectory(atPath: root.path))?.contains { $0.hasPrefix("workspaces.unreadable-") } == true)
    Store.open(spaces.all[1])
    check("its notes are there", Store.shared.notes.map(\.title) == ["Kurtarıldı"] && Store.shared.noteText(note.id) == "Kurtarıldı")
}
