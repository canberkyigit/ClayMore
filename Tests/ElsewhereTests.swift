import AppKit

/// While searching: the line that matches below each title, and what's found in other workspaces and the archives.
func elsewhereTests() {
    // Excerpts.
    func excerpt(_ text: String, _ query: String) -> String { Search.set(query); return Search.excerpt(of: text) }
    let note = "Toplantı\n\ngündem kısa\n- [ ] teklifi Ayşe'ye gönder\nson satır teklif bütçe"
    check("the line with the word", excerpt(note, "gonder") == "…Ayşe'ye gönder", excerpt(note, "gonder"))
    check("ı, İ and accents", excerpt("Not\nIşık hızı", "isik") == "Işık hızı" && excerpt("Not\nİŞİK", "isik") == "İŞİK")
    check("the line with most of the words wins", excerpt(note, "teklif butce").contains("bütçe"), excerpt(note, "teklif butce"))
    check("a match in the title shows the first line below", excerpt(note, "toplanti") == "gündem kısa")
    check("just a title: nothing below", excerpt("Toplantı", "toplanti").isEmpty && excerpt("", "a").isEmpty && excerpt("\n \n", "a").isEmpty)
    check("starts near a far match", { let e = excerpt("Not\nbu satır oldukça uzun ama aranan kelime sonda: hazine burada", "hazine")
        return e.hasPrefix("…") && e.count < 40 && e.contains("hazine burada") }())
    let page = "Not\n" + String(repeating: "👩‍👩‍👧 boş ", count: 100_000) + "hazine" + String(repeating: " son", count: 100_000)
    let began = Date()
    let long = excerpt(page, "hazine")
    check("a line that's a whole page is cut, quickly", long.contains("hazine") && long.count < 250 && Date().timeIntervalSince(began) < 0.5, (long.count, Date().timeIntervalSince(began)))
    Search.set("isik")
    let marked = Search.marked("Işık, ışık", [:])
    var marks: [NSRange] = []
    marked.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: marked.length)) { value, range, _ in if value != nil { marks.append(range) } }
    check("every match is marked", marks == [NSRange(location: 0, length: 4), NSRange(location: 6, length: 4)], marks)
    Search.set("")

    // Another workspace, written before the app opens it.
    let work = try! Workspaces.shared.add(name: "İş")
    let other = Store(workspace: work.id)
    let offer = NoteMeta(title: "Müşteri"), old = NoteMeta(title: "Silinen müşteri notu")
    other.addNote(offer, text: "Müşteri\n\nzirve toplantısı cuma", at: 0)
    other.addNote(old, text: "Silinen müşteri notu\nzirve eskisi", at: 0)
    other.archiveNote(old.id, text: "Silinen müşteri notu\nzirve eskisi")
    let task = TaskItem(title: "Sunum", detail: "zirve için slayt")
    other.insert(task, column: 1, row: 0)
    other.insert(TaskItem(title: "Zirve bitti"), column: 2, row: 0)
    other.archiveDone()
    other.finishWrites()

    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let content = window.contentView!
    let split = content.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let board = split.subviews.compactMap { $0 as? BoardView }.first!
    let archiveButton = content.subviews.compactMap { $0 as? ArchiveButton }.first!
    let list = notes.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first { !($0 is ElsewhereTableView) }!
    let found = notes.elsewhere
    var store: Store { Store.shared }
    func rows() -> [String] {
        found.rows.map { row in switch row { case .header(let s): "# " + s; case .item(let item): item.title } }
    }
    func click(_ title: String) {
        found.open(row: rows().firstIndex(of: title)!)
        pump(0.3)
    }
    pump(0.4)

    // Here: a second line under each title.
    delegate.setSearch("fabrica")
    pump(0.1)
    let row = store.notes.firstIndex { $0.title == "Trip to Lisbon" }!
    let cell = list.view(atColumn: 0, row: row, makeIfNecessary: true) as! NoteCell
    check("a note shows the line that matches", cell.excerpt?.contains("Fábrica") == true && list.rowHeight == NoteCell.tallRow, cell.excerpt ?? "nil")
    delegate.setSearch("flights")
    pump(0.1)
    check("it follows the search", (list.view(atColumn: 0, row: row, makeIfNecessary: true) as! NoteCell).excerpt == "Flights booked. Café list: Fábrica, Copenhagen Coffee Lab")
    check("nothing elsewhere, no list", found.isHidden && rows().isEmpty)
    delegate.setSearch("")
    pump(0.1)
    check("afterwards rows are as before", list.rowHeight == NoteCell.row && (list.view(atColumn: 0, row: row, makeIfNecessary: true) as! NoteCell).excerpt == nil
          && list.enclosingScrollView!.frame.maxY > notes.bounds.height - 30)

    // Elsewhere.
    let here = store.columns[0].first { $0.title == "Call the dentist" }!
    _ = store.update(here.id, title: here.title, detail: "zirve sonrası", priority: .none)
    board.columns[0].reload()
    let r = store.locate(here.id)!
    board.delete(column: r.column, row: r.row)
    delegate.setSearch("ZİRVE")
    pump(0.3)
    check("other workspaces, then this archive, then theirs", rows() == ["# İş", "Müşteri", "Sunum", "# Archive", "Call the dentist", "# İş · Archive", "Silinen müşteri notu", "Zirve bitti"], rows())
    check("right below the matches here", !found.isHidden && !notes.hasMatch && found.frame.minY == list.enclosingScrollView!.frame.minY
          && found.frame.maxY <= notes.bounds.height - 12, found.frame)
    let foundCell = found.table.view(atColumn: 0, row: 2, makeIfNecessary: true) as! NoteCell
    check("with their lines too", foundCell.isTask && foundCell.excerpt == "zirve için slayt", foundCell.excerpt ?? "nil")
    check("looking changed nothing there", Store(workspace: work.id).notes.map(\.title) == ["Müşteri"] && Workspaces.shared.current.isMain)

    // Both lists, and too many to fit.
    delegate.setSearch("i")
    pump(0.3)
    let top = list.enclosingScrollView!.frame
    check("both lists share the space", notes.hasMatch && !found.isHidden && top.height > 0 && found.frame.minY == top.maxY && found.frame.height >= NoteCell.tallRow
          && found.frame.maxY <= notes.bounds.height - 12, (top, found.frame))
    // Typing on: only the last search counts.
    for q in ["z", "zi", "zir", "zirv", "sunum"] { delegate.setSearch(q) }
    pump(0.3)
    check("fast typing ends with the right results", rows() == ["# İş", "Sunum"], rows())

    // Opening one.
    delegate.setSearch("zirve")
    pump(0.3)
    click("Call the dentist")
    let archive = content.subviews.compactMap { $0 as? ArchiveView }.first
    check("an archived task opens in the archive", archiveButton.isOpen && archive?.section == .tasks && archive?.list.selectedRow == 0)
    delegate.toggleArchive(nil)
    pump(0.3)
    click("Müşteri")
    check("a note opens in its workspace, at the match", Workspaces.shared.current.id == work.id && store.currentNoteID == offer.id && !archiveButton.isOpen
          && (notes.textView.string as NSString).substring(with: notes.textView.selectedRange()) == "zirve", notes.textView.string)
    check("the search is over", !Search.isActive && found.isHidden && list.rowHeight == NoteCell.row)

    delegate.setSearch("hızında")
    pump(0.3)
    check("the first workspace is found from the other", rows() == ["# Main", "Interview questions"], rows())
    delegate.setSearch("passport")
    pump(0.3)
    click("Renew passport")
    let todo = board.columns[0].table
    check("a task is selected on its board", Workspaces.shared.current.isMain && todo.selectedRow >= 0 && store.columns[0][todo.selectedRow].title == "Renew passport")

    // ↩ with matches only elsewhere goes to the list; ↩ there opens.
    delegate.setSearch("slayt")
    pump(0.3)
    _ = delegate.control(NSControl(), textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    check("↩ goes to what was found elsewhere", window.firstResponder === found.table && found.table.selectedRow == 1 && Workspaces.shared.current.isMain)
    delegate.setSearch("eskisi")
    pump(0.3)
    click("Silinen müşteri notu")
    let theirs = content.subviews.compactMap { $0 as? ArchiveView }.first
    check("another workspace's archive opens there", Workspaces.shared.current.id == work.id && archiveButton.isOpen && theirs?.section == .notes && theirs?.list.selectedRow == 0)
    delegate.toggleArchive(nil)
    pump(0.3)

    // Moved while searching.
    delegate.setSearch("zirve")
    pump(0.3)
    notes.move(offer.id, to: Workspaces.shared.all[0])
    pump(0.3)
    check("a note that moves is found where it went", rows().starts(with: ["# Main", "Müşteri"]), rows())
}
