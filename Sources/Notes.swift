import AppKit

/// Notes pane: a clickable list of notes on the left, a plain-text editor on the right.
/// A note's title is its first line; edits autosave and move the note to the top of its group (pinned / others).
final class NotesView: FlippedView, NSTextViewDelegate, NSTextStorageDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let textView: EditorTextView
    private let editorScroll: NSScrollView
    private let list = NoteListTableView()
    private let listScroll = NSScrollView()
    /// What the search found in other places, below the notes.
    let elsewhere = ElsewhereList()
    private let titleLabel = NSTextField(labelWithString: "")
    private let addButton = NSButton()
    private let boardGlow = EdgeGlow(color: .systemBlue, toolTip: "Show the board")
    let unreadableView = UnreadableNoteView()
    /// On while the board is hidden.
    var showsBoardGlow = false { didSet { boardGlow.isHidden = !showsBoardGlow } }
    /// Called with the selected text when the user turns it into a task.
    var onCreateTask: ((String) -> Void)?
    /// Called with a task for each selected line.
    var onCreateTasks: (([TaskItem]) -> Void)?
    /// Called with the column a task was taken from, or put back in.
    var onBoardChanged: ((Int) -> Void)?
    /// A task is being dragged over the list.
    private var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
    /// Called before a new note is shown, so an active search doesn't hide it.
    var onNewNote: (() -> Void)?
    private var currentID = UUID()
    private var pendingSave: DispatchWorkItem?
    private var selections: [UUID: NSRange] = [:]
    private var syncingSelection = false
    /// Text edited since the last link scan, kept as offsets from the start and from the end
    /// so later edits elsewhere don't invalidate it. Int.max = nothing to scan.
    private var linkScanStart = Int.max
    private var linkScanTail = Int.max

    private static let sidebarWidth: CGFloat = 176
    private static let fontSizeKey = "NotesFontSize"
    private static let defaultFontSize: CGFloat = 14
    private static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.2
        return p
    }()

    private var notes: [NoteMeta] { Store.shared.notes }

    override init(frame: NSRect) {
        editorScroll = EditorTextView.scrollableTextView()
        textView = editorScroll.documentView as! EditorTextView
        super.init(frame: frame)
        clipsToBounds = true

        titleLabel.attributedStringValue = Theme.headerString("Notes")
        addSubview(titleLabel)

        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Note")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        addButton.isBordered = false
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "New Note (⇧⌘N)"
        addButton.target = self
        addButton.action = #selector(addClicked)
        addSubview(addButton)

        list.configureAsPlainList()
        list.notesView = self
        list.rowHeight = NoteCell.row
        list.dataSource = self
        list.delegate = self
        list.setDraggingSourceOperationMask(.copy, forLocal: true) // drop on a column → task
        let menu = NSMenu()
        menu.delegate = self
        list.menu = menu
        listScroll.documentView = list
        listScroll.configurePlain()
        addSubview(listScroll)
        elsewhere.isHidden = true
        addSubview(elsewhere)

        textView.configurePlainText()
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 16, height: 12) // first line level with the "NOTES" header
        textView.insertionPointColor = .controlAccentColor
        // Links keep the text cursor: a plain click edits, ⌘-click opens (see clickedOnLink).
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.iBeam,
        ]
        textView.defaultParagraphStyle = Self.paragraph
        textView.delegate = self
        textView.textStorage?.delegate = self
        editorScroll.configurePlain()
        editorScroll.wantsLayer = true // clip scrolled text to the panel's rounded corners
        editorScroll.layer?.cornerRadius = 12
        editorScroll.layer?.masksToBounds = true
        addSubview(editorScroll)
        unreadableView.onRetry = { [weak self] in
            if self?.readAgain() == true { self?.focusEditor() } else { NSSound.beep() }
        }
        unreadableView.onShowInFinder = { [weak self] in
            if let self { showInFinder(currentID) }
        }
        addSubview(unreadableView)
        addSubview(boardGlow)
        registerForDraggedTypes([.claymoreTask])

        resizeSubviews(withOldSize: .zero)

        loadStore()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows the open workspace's notes, at launch and after switching to another one.
    func loadStore() {
        pendingSave?.cancel()
        pendingSave = nil
        selections = [:]
        let store = Store.shared
        let start = store.notes.first(where: { $0.id == store.currentNoteID }) ?? store.notes.first ?? store.createNote()
        showNote(start.id)
        // Always start on a blank note; the last one stays in the list.
        if !editorIsEmpty { showNote(store.createNote().id) }
        reloadList()
    }

    // MARK: - Layout & drawing

    // Two rounded panels (note list, editor) spaced like the kanban columns.
    // The 12pt left margin mirrors the board's right margin around the split divider.
    private var listPanel: NSRect {
        NSRect(x: 12, y: Theme.topInset, width: Self.sidebarWidth, height: max(0, bounds.height - Theme.topInset - 12))
    }

    private var editorPanel: NSRect {
        let list = listPanel
        let x = list.maxX + 10
        return NSRect(x: x, y: list.minY, width: max(0, max(bounds.width, slideWidth ?? 0) - x - 12), height: list.height)
    }

    /// Least width to lay out for while the divider moves; what doesn't fit is off the right edge.
    var slideWidth: CGFloat? {
        didSet {
            guard slideWidth != oldValue else { return }
            resizeSubviews(withOldSize: bounds.size)
            needsDisplay = true
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let list = listPanel
        titleLabel.frame = NSRect(x: list.minX + 14, y: list.minY + 12, width: 100, height: 16)
        addButton.frame = NSRect(x: list.maxX - 34, y: list.minY + 8, width: 24, height: 24)
        layOutLists()
        editorScroll.frame = editorPanel
        unreadableView.frame = editorPanel
        boardGlow.frame = NSRect(x: 0, y: list.minY, width: list.minX, height: list.height)
    }

    /// What was found elsewhere comes right below the matching notes. If they don't all fit, each scrolls, and it gets
    /// a bit less than half.
    private func layOutLists() {
        let panel = listPanel, top = panel.minY + 38, height = max(0, panel.maxY - top - 6)
        var listHeight = height
        if !elsewhere.isHidden {
            let notesHeight = CGFloat(notes.count - list.hiddenRowIndexes.count) * list.rowHeight
            let below = min(elsewhere.contentHeight, max(floor(height * 0.45), height - notesHeight))
            listHeight = min(notesHeight, height - below)
            elsewhere.frame = NSRect(x: panel.minX, y: top + listHeight, width: panel.width, height: height - listHeight)
        }
        listScroll.frame = NSRect(x: panel.minX, y: top, width: panel.width, height: listHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.windowBG.setFill()
        dirtyRect.fill()
        Theme.columnBG.setFill()
        NSBezierPath(roundedRect: listPanel, xRadius: 12, yRadius: 12).fill()
        if isDropTarget {
            NSColor.controlAccentColor.setStroke()
            let outline = NSBezierPath(roundedRect: listPanel.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
            outline.lineWidth = 2
            outline.stroke()
        }
        Theme.notesBG.setFill()
        NSBezierPath(roundedRect: editorPanel, xRadius: 12, yRadius: 12).fill()
    }

    // MARK: - Switching notes

    private var baseAttributes: [NSAttributedString.Key: Any] { Self.textAttributes }

    /// How note text looks, here and in the archive.
    static var textAttributes: [NSAttributedString.Key: Any] {
        [.font: Self.font(size: Self.storedFontSize), .paragraphStyle: Self.paragraph, .foregroundColor: NSColor.labelColor]
    }

    /// Stops at the first visible character, so it's cheap enough to check on every keystroke.
    private var editorIsEmpty: Bool {
        !unreadable && !textView.string.contains { !$0.isWhitespace }
    }

    /// The open note's file can't be read. A message takes the editor's place, and nothing is saved to or removed from disk.
    private(set) var unreadable = false {
        didSet {
            textView.isEditable = !unreadable
            editorScroll.isHidden = unreadable
            unreadableView.isHidden = !unreadable
        }
    }

    /// Shows the open note if it couldn't be read before and can be now.
    @discardableResult
    func readAgain() -> Bool {
        guard unreadable else { return true }
        guard Store.shared.savedText(currentID) != nil else { return false }
        showNote(currentID)
        reloadList()
        return true
    }

    private func showNote(_ id: UUID) {
        currentID = id
        Store.shared.currentNoteID = id
        let saved = Store.shared.savedText(id), text = saved ?? ""
        if unreadable != (saved == nil) { unreadable = saved == nil }
        let attrs = baseAttributes
        textView.updateResizeHandle(at: nil)
        textView.baseAttributes = attrs
        textView.string = text
        if Images.names(in: text).isEmpty {
            textView.textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: (text as NSString).length))
        } else {
            textView.textStorage?.setAttributedString(Images.render(text, attrs))
        }
        let length = textView.textStorage?.length ?? 0
        textView.typingAttributes = attrs
        var sel = selections[id] ?? NSRange(location: length, length: 0)
        if NSMaxRange(sel) > length { sel = NSRange(location: length, length: 0) }
        textView.setSelectedRange(sel)
        textView.scrollRangeToVisible(sel)
        // Drop the previous note's typing undo only; deleted notes and tasks stay undoable.
        if let storage = textView.textStorage { textView.undoManager?.removeAllActions(withTarget: storage) }
        // Off the launch path: the first frame doesn't wait for link detection.
        DispatchQueue.main.async { [weak self] in self?.detectLinks() }
    }

    private func open(_ id: UUID) {
        guard id != currentID else { return }
        // Saving moves the previous note to the top, so reload only after the switch.
        flush(reload: false)
        selections[currentID] = textView.selectedRange()
        let previous = currentID
        let dropPrevious = editorIsEmpty // blank notes vanish when you leave them
        showNote(id)
        if Search.isActive { revealFirstMatch() }
        if dropPrevious {
            Store.shared.deleteNote(previous)
            selections[previous] = nil
        }
        // Called from a selection callback; reload on the next turn.
        DispatchQueue.main.async { [weak self] in self?.reloadList() }
    }

    func newNote() {
        onNewNote?()
        if editorIsEmpty { focusEditor(); return }
        flush()
        selections[currentID] = textView.selectedRange()
        showNote(Store.shared.createNote().id)
        reloadList()
        focusEditor()
    }

    // MARK: - Files

    /// Opens a file's text as a new note, from the top.
    func openFile(text: String, path: String) {
        onNewNote?()
        let meta = Store.shared.createNote(text: text, file: path)
        selections[meta.id] = NSRange(location: 0, length: 0)
        open(meta.id)
        focusEditor()
    }

    /// Adds images to the open note, below the line at `index` or the cursor.
    func insertImages(_ names: [String], at index: Int? = nil) {
        if unreadable { newNote() }
        textView.insertImages(names, at: index)
        focusEditor()
    }

    @objc private func menuInsertImage(_ sender: NSMenuItem) { chooseImages(at: sender.tag) }

    /// Picks image files to add below the line at `index` or the cursor.
    func chooseImages(at index: Int? = nil) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.textView.onDropFiles?(panel.urls, index) }
        }
    }

    var canSaveToFile: Bool { !editorIsEmpty && !unreadable && window?.attachedSheet == nil }

    /// ⌘S: saves a copy of the open note anywhere on the Mac. The note itself keeps autosaving here.
    func saveToFile() {
        guard canSaveToFile, let window else { return }
        flush() // the title may be newer than the last autosave
        guard let meta = notes.first(where: { $0.id == currentID }) else { return }
        let text = textView.plainText
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Files.suggestedName(for: meta)
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        if let folder = meta.file.map({ ($0 as NSString).deletingLastPathComponent }), FileManager.default.fileExists(atPath: folder) {
            panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Files.write(text, to: url) } catch { NSAlert(error: error).runModal() }
        }
    }

    func focusEditor() { window?.makeFirstResponder(unreadable ? list : textView) }

    @objc private func addClicked() { newNote() }

    func reloadList() {
        syncingSelection = true
        list.reloadData() // also unhides every row
        if let row = notes.firstIndex(where: { $0.id == currentID }) {
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            list.scrollRowToVisible(row)
        }
        syncingSelection = false
        applySearch()
    }

    // MARK: - Search

    /// Hides the notes the search doesn't match (title or text), and the open note while it's blank:
    /// a fresh note joins the list when it is first saved with a title. The open note stays in the editor either way.
    /// While the notes are still being read (just after launch) it goes by their titles, unless it has to be `complete`.
    func applySearch(complete: Bool = false) {
        // Row indexes below must match the store's; a reload re-applies the search.
        guard list.numberOfRows == notes.count else { reloadList(); return }
        let blank = editorIsEmpty
        let hidden = IndexSet(notes.indices.filter { row in
            let id = notes[row].id
            return (id == currentID && blank) || (Search.isActive && !matchesSearch(notes[row], complete: complete))
        })
        let current = list.hiddenRowIndexes
        if hidden != current {
            syncingSelection = true
            list.unhideRows(at: current.subtracting(hidden), withAnimation: [])
            list.hideRows(at: hidden.subtracting(current), withAnimation: [])
            syncingSelection = false
        }
        // While searching, each note also shows where it matches.
        resetExcerpts()
        let height = Search.isActive ? NoteCell.tallRow : NoteCell.row
        let wasSearching = list.rowHeight != NoteCell.row
        if list.rowHeight != height { list.rowHeight = height }
        if Search.isActive || wasSearching {
            list.enumerateAvailableRowViews { [self] view, row in
                if notes.indices.contains(row), !hidden.contains(row), let cell = view.view(atColumn: 0) as? NoteCell { configure(cell, row: row) }
            }
        }
        layOutLists()
    }

    private func configure(_ cell: NoteCell, row: Int) {
        let meta = notes[row]
        cell.title = meta.title
        cell.pinned = meta.pinned
        cell.terms = Search.terms
        cell.excerpt = Search.isActive ? excerpt(of: meta) : nil
        cell.needsDisplay = true
    }

    /// The matching line of each note on screen, for the current search. They're looked up in the background, so typing
    /// never waits for them; until one is there, the row keeps the last one.
    private var excerpts: [UUID: String] = [:]
    private var lastExcerpts: [UUID: String] = [:]
    private var excerptWork: [UUID: DispatchWorkItem] = [:]
    private static let excerptQueue = DispatchQueue(label: "claymore.excerpts", qos: .userInitiated, attributes: .concurrent)

    private func resetExcerpts() {
        excerptWork.values.forEach { $0.cancel() }
        excerptWork = [:]
        lastExcerpts = Search.isActive ? lastExcerpts.merging(excerpts) { $1 } : [:]
        excerpts = [:]
    }

    private func excerpt(of meta: NoteMeta) -> String {
        if let known = excerpts[meta.id] { return known }
        if excerptWork[meta.id] == nil { findExcerpt(meta) }
        return lastExcerpts[meta.id] ?? " " // room for it, so the title doesn't jump
    }

    private func findExcerpt(_ meta: NoteMeta) {
        let id = meta.id, terms = Search.terms, isFile = meta.file != nil
        let open = id == currentID && !unreadable ? textView.plainText : nil // may have unsaved edits
        let read = Store.shared.textReader(id)
        var work: DispatchWorkItem!
        work = DispatchWorkItem { [weak self] in
            // An opened file's title is its name, not its first line.
            let text = (open ?? read()).map { (isFile ? "-\n" : "") + Images.strip($0) }
            let excerpt = text.map { Search.excerpt(of: $0, terms: terms) } ?? ""
            DispatchQueue.main.async { [work] in
                guard let self, let work, !work.isCancelled else { return }
                self.excerptWork[id] = nil
                self.excerpts[id] = excerpt
                guard let row = self.notes.firstIndex(where: { $0.id == id }), row < self.list.numberOfRows,
                      let cell = self.list.view(atColumn: 0, row: row, makeIfNecessary: false) as? NoteCell else { return }
                self.configure(cell, row: row)
            }
        }
        excerptWork[id] = work
        Self.excerptQueue.async(execute: work)
    }

    func showElsewhere(_ items: [FoundItem], terms: [String]) {
        elsewhere.show(items, terms: terms)
        elsewhere.isHidden = items.isEmpty
        layOutLists()
    }

    /// Opens a note found from another workspace, at the words that were searched for.
    func reveal(_ id: UUID, terms: [String]) {
        guard notes.contains(where: { $0.id == id }) else { NSSound.beep(); return }
        open(id)
        focusEditor()
        revealFirstMatch(terms)
    }

    private func matchesSearch(_ meta: NoteMeta, complete: Bool) -> Bool {
        // The open note may have unsaved edits. A file's name isn't part of its text.
        let text = if meta.id == currentID && !unreadable { Search.fold(textView.string) } else if complete { Store.shared.searchText(ofNote: meta.id) } else {
            Store.shared.loadedSearchText(ofNote: meta.id) ?? Search.fold(meta.title)
        }
        return Search.matches(folded: meta.file == nil ? text : Search.fold(meta.title) + "\n" + text)
    }

    var hasMatch: Bool { list.hiddenRowIndexes.count < notes.count }

    /// Opens the first matching note at its first match (↩ / ↓ in the search field). False if no note matches.
    func openFirstMatch(focusList: Bool) -> Bool {
        guard let row = notes.indices.first(where: { !list.hiddenRowIndexes.contains($0) }) else { return false }
        let id = notes[row].id
        if id == currentID { revealFirstMatch() } else { open(id) }
        if focusList { window?.makeFirstResponder(list) } else { focusEditor() }
        return true
    }

    /// Selects and flashes the first search word in the open note.
    private func revealFirstMatch(_ terms: [String] = Search.terms) {
        guard let term = terms.first else { return }
        let range = Search.range(of: term, in: Search.searchable(textView.string))
        guard range.location != NSNotFound else { return }
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
    }

    // MARK: - Deleting

    func deleteSelectedNote() {
        if list.selectedRow >= 0 { delete(notes[list.selectedRow].id) }
    }

    /// Moves the note to the archive right away, no confirmation: ⌘Z brings it back where it was.
    private func delete(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let text = latestText(of: id)
        let blank = text.map { !$0.contains { !$0.isWhitespace } } ?? false // nothing worth keeping
        let wasCurrent = id == currentID
        if wasCurrent {
            pendingSave?.cancel()
            pendingSave = nil
        }
        if blank { Store.shared.deleteNote(id) } else { Store.shared.archiveNote(id, text: text) }
        selections[id] = nil
        if wasCurrent { showNote((notes.first ?? Store.shared.createNote()).id) }
        reloadList()

        guard !blank else { return }
        undoManager?.registerUndo(withTarget: self) { view in
            if Store.shared.restoreArchivedNote(id, at: index) { view.open(id) }
        }
        undoManager?.setActionName("Delete Note")
    }

    /// Moves the note to another workspace. No undo: that could only bring it back while this one stays open.
    func move(_ id: UUID, to workspace: Workspace) {
        guard let meta = notes.first(where: { $0.id == id }) else { return }
        let wasCurrent = id == currentID
        if wasCurrent { textView.breakUndoCoalescing() }
        guard let text = latestText(of: id), Store.shared.copyNote(meta, text: text, to: workspace) else {
            WorkspaceMenu.showMoveError(to: workspace, in: window)
            return
        }
        discard(id)
    }

    // MARK: - Task → note

    // A card dropped anywhere on the list panel becomes a note.
    private func canTake(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.availableType(from: [.claymoreTask]) != nil
            && listPanel.contains(convert(info.draggingLocation, from: nil))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropTarget = canTake(sender)
        return isDropTarget ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        guard canTake(sender), let id = sender.draggingPasteboard.string(forType: .claymoreTask).flatMap(UUID.init(uuidString:)) else { return false }
        return makeNote(fromTask: id)
    }

    /// Turns a task into a note, which opens. ⌘Z turns it back.
    @discardableResult
    func makeNote(fromTask id: UUID) -> Bool {
        guard let (c, r) = Store.shared.locate(id) else { return false }
        let task = Store.shared.columns[c][r], text = Store.noteText(fromTask: task)
        guard !text.isEmpty else { NSSound.beep(); return false }
        onNewNote?()
        flush(reload: false)
        // The note is on disk before the task goes.
        let meta = NoteMeta(title: Store.title(from: text))
        Store.shared.addNote(meta, text: text, at: 0)
        Store.shared.remove(column: c, row: r)
        onBoardChanged?(c)
        open(meta.id)
        reloadList()

        undoManager?.registerUndo(withTarget: self) { view in
            guard Store.shared.locate(id) == nil else { return }
            Store.shared.insert(task, column: c, row: r)
            view.onBoardChanged?(c)
            // A note that's been written in since is kept as well.
            if view.latestText(of: meta.id) == text { view.discard(meta.id) }
        }
        undoManager?.setActionName("Turn into Note")
        return true
    }

    /// Removes a note for good, without the archive.
    private func discard(_ id: UUID) {
        guard notes.contains(where: { $0.id == id }) else { return }
        let wasCurrent = id == currentID
        if wasCurrent {
            pendingSave?.cancel()
            pendingSave = nil
        }
        Store.shared.deleteNote(id)
        selections[id] = nil
        if wasCurrent { showNote((notes.first ?? Store.shared.createNote()).id) }
        reloadList()
    }

    // MARK: - List

    func numberOfRows(in tableView: NSTableView) -> Int { notes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.reusableView(NoteCell.reuseID) { NoteCell() }
        configure(cell, row: row)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRowView() }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let text = latestText(of: notes[row].id) else { return nil }
        let item = NSPasteboardItem()
        item.setString(text, forType: .claymoreNote)
        return item
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, list.selectedRow >= 0 else { return }
        open(notes[list.selectedRow].id)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard list.clickedRow >= 0 else { return }
        let pinTitle = notes[list.clickedRow].pinned ? "Unpin" : "Pin to Top"
        menu.addItem(withTitle: pinTitle, action: #selector(menuTogglePin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(menuShowInFinder), keyEquivalent: "").target = self
        let meta = notes[list.clickedRow]
        if let move = WorkspaceMenu.moveItem(target: self, action: #selector(menuMoveToWorkspace(_:))) {
            menu.addItem(move)
        }
        menu.addItem(InfoMenu.item(created: meta.created, edited: meta.modified))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete Note", action: #selector(menuDelete), keyEquivalent: "").target = self
    }

    @objc private func menuDelete() { delete(notes[list.clickedRow].id) }

    @objc private func menuMoveToWorkspace(_ sender: NSMenuItem) {
        guard list.clickedRow >= 0, let workspace = WorkspaceMenu.workspace(of: sender) else { return }
        move(notes[list.clickedRow].id, to: workspace)
    }

    @objc private func menuTogglePin() {
        Store.shared.togglePin(notes[list.clickedRow].id)
        reloadList()
    }

    /// Notes are already plain .txt files, so reveal the file instead of exporting a copy.
    @objc private func menuShowInFinder() { showInFinder(notes[list.clickedRow].id) }

    private func showInFinder(_ id: UUID) {
        if id == currentID { flush() } // may reorder the list, hence the id above
        let url = Store.shared.noteURL(id)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent()) // blank note, not written yet
        }
    }

    /// The open note may have unsaved edits, so read it from the editor rather than disk. Nil if it can't be read.
    private func latestText(of id: UUID) -> String? {
        id == currentID && !unreadable ? textView.plainText : Store.shared.savedText(id)
    }

    // MARK: - Saving

    func textDidChange(_ notification: Notification) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save(sync: false) }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func flush(reload: Bool = true) {
        guard pendingSave != nil else { return }
        save(sync: true, reload: reload)
    }

    private func save(sync: Bool, reload: Bool = true) {
        pendingSave?.cancel()
        pendingSave = nil
        guard !unreadable else { return }
        if Store.shared.saveNote(currentID, text: textView.plainText, sync: sync), reload { reloadList() }
        detectLinks()
    }

    // MARK: - Editing helpers

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        sel == #selector(NSResponder.insertNewline(_:)) && continueList()
    }

    /// Return on a list item starts the next one ("- ", "2. ", "- [ ] "); on an empty item it ends the list.
    private func continueList() -> Bool {
        let text = textView.string as NSString
        let cursor = textView.selectedRange()
        guard cursor.length == 0 else { return false }
        let line = text.lineRange(for: NSRange(location: cursor.location, length: 0))
        let beforeCursor = text.substring(with: NSRange(location: line.location, length: cursor.location - line.location))
        guard let item = ListItem(beforeCursor) else { return false }
        let lineEnd = NSMaxRange(line) - (text.substring(with: line).hasSuffix("\n") ? 1 : 0)
        let afterCursor = text.substring(with: NSRange(location: cursor.location, length: lineEnd - cursor.location))
        if item.isEmpty && afterCursor.trimmingCharacters(in: .whitespaces).isEmpty {
            textView.insertText("", replacementRange: NSRange(location: line.location, length: lineEnd - line.location))
        } else {
            textView.insertText("\n" + item.next, replacementRange: cursor)
        }
        return true
    }

    // Typing right after a link shouldn't extend it.
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        textView.typingAttributes = baseAttributes // nor a line under an image take its spacing
        return true
    }

    /// ⌘-click opens a link; a plain click just puts the cursor there, so links can be edited like any text.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true { return false } // AppKit opens it
        textView.setSelectedRange(NSRange(location: charIndex, length: 0))
        return true
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        linkScanStart = min(linkScanStart, editedRange.location)
        linkScanTail = min(linkScanTail, textStorage.length - NSMaxRange(editedRange))
    }

    /// Makes URLs clickable, which plain-text views don't on their own, and styles checklists.
    /// Only rescans the paragraphs edited since the last call, so long notes stay smooth.
    private func detectLinks() {
        guard let storage = textView.textStorage, let detector = Self.linkDetector, linkScanStart != .max else { return }
        let text = storage.string as NSString
        let start = min(linkScanStart, text.length)
        let end = max(start, text.length - linkScanTail)
        linkScanStart = .max
        linkScanTail = .max
        // URLs never span lines, so the edited paragraphs are all that can change.
        let range = text.paragraphRange(for: NSRange(location: start, length: end - start))
        guard range.length < 1_000_000 else { return } // a huge opened file: not worth the wait
        textView.styleChecklists(in: range)
        // Skip the detector (and the relayout) when there's nothing that could be or was a link.
        let paragraphs = text.substring(with: range).lowercased()
        let mayHaveLinks = paragraphs.contains("://") || paragraphs.contains("www.") || paragraphs.contains("@")
        var hadLinks = false
        storage.enumerateAttribute(.link, in: range) { value, _, stop in
            if value != nil { hadLinks = true; stop.pointee = true }
        }
        guard mayHaveLinks || hadLinks else { return }
        storage.beginEditing()
        storage.removeAttribute(.link, range: range)
        if mayHaveLinks {
            detector.enumerateMatches(in: storage.string, range: range) { match, _, _ in
                guard let match, let url = match.url else { return }
                // Only real links, not file names that happen to end in a domain ("notes.md").
                let raw = text.substring(with: match.range).lowercased()
                guard raw.contains("://") || raw.hasPrefix("www.") || url.scheme == "mailto" else { return }
                storage.addAttribute(.link, value: url, range: match.range)
            }
        }
        storage.endEditing()
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        if view.selectedRange().length > 0 {
            let item = NSMenuItem(title: "Create Task", action: #selector(createTaskFromSelection), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            let count = Store.tasks(fromLines: textView.plainText(in: view.selectedRange())).count
            if count > 1 {
                let each = NSMenuItem(title: "Create \(count) Tasks, One per Line", action: #selector(createTasksFromLines), keyEquivalent: "")
                each.target = self
                menu.insertItem(each, at: 1)
            }
        }
        let image = NSMenuItem(title: "Insert Image…", action: #selector(menuInsertImage), keyEquivalent: "")
        image.target = self
        image.tag = charIndex // the line that was clicked
        menu.addItem(.separator())
        menu.addItem(image)
        return menu
    }

    /// True when the editor has focus and text selected (enables ⌘T).
    var canCreateTaskFromSelection: Bool {
        window?.firstResponder === textView && textView.selectedRange().length > 0
    }

    @objc func createTaskFromSelection() {
        let range = textView.selectedRange()
        guard range.length > 0 else { return }
        onCreateTask?(self.textView.plainText(in: range))
    }

    @objc func createTasksFromLines() {
        let tasks = Store.tasks(fromLines: textView.plainText(in: textView.selectedRange()))
        if !tasks.isEmpty { onCreateTasks?(tasks) }
    }

    // MARK: - Font size

    private static var storedFontSize: CGFloat {
        let v = UserDefaults.standard.double(forKey: fontSizeKey)
        return v > 0 ? CGFloat(v) : defaultFontSize
    }

    private static func font(size: CGFloat) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func adjustFontSize(by delta: CGFloat) {
        let size = delta == 0 ? Self.defaultFontSize : min(32, max(10, Self.storedFontSize + delta))
        UserDefaults.standard.set(Double(size), forKey: Self.fontSizeKey)
        textView.font = Self.font(size: size)
        textView.typingAttributes[.font] = textView.font
        textView.baseAttributes = baseAttributes
    }
}

/// Takes the editor's place while the open note's file can't be read.
final class UnreadableNoteView: FlippedView {
    var onRetry: (() -> Void)?
    var onShowInFinder: (() -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "This note can’t be read right now")
    private let text = NSTextField(labelWithString: "Nothing was deleted: its file is left as it is.")
    private let retryButton = FlatButton(title: "Try Again", style: .prominent)
    private let finderButton = FlatButton(title: "Show in Finder", style: .quiet)

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 34, weight: .light)
        icon.contentTintColor = .tertiaryLabelColor
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        text.font = .systemFont(ofSize: 13)
        text.textColor = .secondaryLabelColor
        for label in [title, text] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
        }
        for (button, action) in [(retryButton, #selector(retry)), (finderButton, #selector(showInFinder))] {
            button.target = self
            button.action = action
        }
        for view in [icon, title, text, retryButton, finderButton] { addSubview(view) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func retry() { onRetry?() }
    @objc private func showInFinder() { onShowInFinder?() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let y = floor(bounds.midY) - 80, midX = floor(bounds.midX)
        icon.frame = NSRect(x: midX - 30, y: y, width: 60, height: 46)
        title.frame = NSRect(x: 8, y: y + 56, width: max(0, bounds.width - 16), height: 20)
        text.frame = NSRect(x: 8, y: y + 80, width: max(0, bounds.width - 16), height: 18)
        retryButton.frame = NSRect(x: midX - 104, y: y + 112, width: 90, height: 28)
        finderButton.frame = NSRect(x: midX - 6, y: y + 112, width: 110, height: 28)
    }
}

final class NoteListTableView: NSTableView {
    weak var notesView: NotesView?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: notesView?.deleteSelectedNote() // delete, fwd-delete
        case 36, 76, 124: notesView?.focusEditor()    // return, enter, →
        default: super.keyDown(with: event)
        }
    }
}

/// One row in the notes list, drawn directly.
final class NoteCell: NSView {
    static let reuseID = NSUserInterfaceItemIdentifier("note")
    /// Row heights: with the title only, and with an excerpt below it.
    static let row: CGFloat = 36, tallRow: CGFloat = 52
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let selectedFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let excerptFont = NSFont.systemFont(ofSize: 11)
    private static let lineHeight = NSLayoutManager().defaultLineHeight(for: selectedFont)

    private static let pinImage = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.tertiaryLabelColor])))

    private static let taskImage = NSImage(systemSymbolName: "checkmark.square", accessibilityDescription: "Task")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])))

    var title = ""
    var pinned = false
    /// While searching: the line that matches, and the words to mark.
    var excerpt: String?
    var terms: [String] = []
    /// A task among the search results.
    var isTask = false

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let selected = isInSelectedRow
        let rect = bounds.insetBy(dx: 8, dy: 3)
        Draw.roundedBox(rect, radius: 7, fill: selected ? Theme.card : .clear,
                        stroke: selected ? .controlAccentColor : Theme.cardBorder)
        let hasExcerpt = excerpt?.isEmpty == false
        let titleY = hasExcerpt ? rect.minY + 6 : floor((bounds.height - Self.lineHeight) / 2)
        var textWidth = rect.width - 20, x = rect.minX + 10
        if isTask, let icon = Self.taskImage {
            icon.draw(in: NSRect(x: x, y: titleY + floor((Self.lineHeight - icon.size.height) / 2), width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += icon.size.width + 5
            textWidth -= icon.size.width + 5
        }
        if pinned, let pin = Self.pinImage {
            let size = pin.size
            pin.draw(in: NSRect(x: rect.maxX - 10 - size.width, y: titleY + floor((Self.lineHeight - size.height) / 2),
                                width: size.width, height: size.height))
            textWidth -= size.width + 6
        }
        let text = title.isEmpty ? "New Note" : title
        let color: NSColor = title.isEmpty ? .tertiaryLabelColor : selected ? .labelColor : .secondaryLabelColor
        let font = selected ? Self.selectedFont : Self.font, options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let line = NSRect(x: x, y: titleY, width: textWidth, height: Self.lineHeight)
        guard excerpt != nil else { Draw.text(text, in: line, [.font: font, .foregroundColor: color]); return }
        Search.marked(text, terms: terms, [.font: font, .foregroundColor: color]).draw(with: line, options: options)
        if let excerpt, hasExcerpt {
            Search.marked(excerpt, terms: terms, [.font: Self.excerptFont, .foregroundColor: NSColor.secondaryLabelColor])
                .draw(with: NSRect(x: rect.minX + 10, y: titleY + Self.lineHeight + 1, width: rect.width - 20, height: 15), options: options)
        }
    }
}

/// A list marker at the start of a line: "-", "- ", "* ", "• ", "1. ", "1) ", optionally followed by "[ ] ".
/// "-" needs no space after it ("-item"), but "--" / "---" are not lists.
private struct ListItem {
    let next: String     // marker for the following line
    let isEmpty: Bool    // the line holds only the marker

    // 1 indent, 2 bullet, 3 space after bullet, 4 number, 5 "." or ")", 6 checkbox
    private static let pattern = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-*•])(?!-)([ \t]*)|(\d{1,3})([.)])[ \t]+)(\[[ xX]\][ \t]*)?"#)

    init?(_ line: String) {
        let ns = line as NSString
        guard let m = Self.pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let marker: String
        if let bullet = group(2) {
            let space = group(3) ?? ""
            if bullet != "-" && space.isEmpty { return nil } // "*bold*" is not a list
            // Bullets continue as "-", keeping the user's spacing ("-item" → "-", "- item" → "- ").
            marker = space.isEmpty ? "-" : "- "
        } else {
            marker = "\((Int(group(4) ?? "") ?? 0) + 1)\(group(5) ?? ".") "
        }
        next = (group(1) ?? "") + marker + (group(6) != nil ? "[ ] " : "")
        isEmpty = m.range.length == ns.length
    }
}
