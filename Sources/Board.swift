import AppKit

final class BoardView: FlippedView {
    private(set) var columns: [ColumnView] = []
    private var popover: NSPopover?
    /// On while the notes are hidden.
    var showsNotesGlow = false { didSet { notesGlow.isHidden = !showsNotesGlow } }
    private let notesGlow = EdgeGlow(color: .systemRed, toolTip: "Show the notes")

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for i in 0..<3 {
            let c = ColumnView(index: i, board: self)
            columns.append(c)
            addSubview(c)
        }
        addSubview(notesGlow)
        updateMarkAllDone()
        resizeSubviews(withOldSize: .zero)
        // Archiving and restoring change columns from outside.
        NotificationCenter.default.addObserver(forName: Store.archiveDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.columns.forEach { if $0.table.numberOfRows != Store.shared.columns[$0.index].count { $0.reload() } }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Least width to lay out for while the divider moves; what doesn't fit is off the left edge.
    var slideWidth: CGFloat? { didSet { if slideWidth != oldValue { resizeSubviews(withOldSize: bounds.size) } } }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let left: CGFloat = 12, right: CGFloat = 12, gap: CGFloat = 10, bottom: CGFloat = 12
        let width = max(bounds.width, slideWidth ?? 0)
        let w = floor((width - left - right - 2 * gap) / 3)
        let h = max(0, bounds.height - Theme.topInset - bottom)
        for (i, c) in columns.enumerated() {
            c.frame = NSRect(x: bounds.width - width + left + CGFloat(i) * (w + gap), y: Theme.topInset, width: w, height: h)
        }
        notesGlow.frame = NSRect(x: bounds.width - right, y: Theme.topInset, width: right, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.windowBG.setFill()
        dirtyRect.fill()
    }

    // MARK: - Workspaces

    var isEditing: Bool { popover != nil }

    /// Saves and closes the task being edited, if any.
    func closeEditor() { popover?.close() }

    /// Shows the open workspace's tasks. Text typed but not added yet stays with the workspace it was typed in.
    func loadStore(leaving old: String) { columns.forEach { $0.loadStore(leaving: old) } }

    /// Moves the task to the same column of another workspace.
    func move(column c: Int, row: Int, to workspace: Workspace) {
        let task = Store.shared.columns[c][row]
        guard Store.shared.copyTask(task, column: c, to: workspace) else {
            WorkspaceMenu.showMoveError(to: workspace, in: window)
            return
        }
        Store.shared.remove(column: c, row: row)
        columns[c].reload()
        columns[c].select(row: min(row, columns[c].table.numberOfRows - 1), focus: false)
    }

    // MARK: - Focus

    func focus(column c: Int) {
        guard (0..<3).contains(c) else { return }
        let col = columns[c]
        let selected = col.table.selectedRow
        if selected >= 0 && !col.table.hiddenRowIndexes.contains(selected) {
            col.select(row: selected, focus: true)
        } else if let row = col.firstVisibleRow {
            col.select(row: row, focus: true)
        } else {
            col.focusAddField()
        }
    }

    // MARK: - Search

    /// Called before a task is added, so an active search doesn't hide the new card.
    var onAdd: (() -> Void)?

    func applySearch() { columns.forEach { $0.applySearch() } }

    var hasMatch: Bool { columns.contains { $0.firstVisibleRow != nil } }

    /// Selects the first matching card (↩ / ↓ in the search field when no note matches).
    func focusFirstMatch() -> Bool {
        guard let col = columns.first(where: { $0.firstVisibleRow != nil }), let row = col.firstVisibleRow else { return false }
        col.select(row: row, focus: true)
        return true
    }

    /// Selects a task and scrolls to it.
    func reveal(_ id: UUID) {
        guard let (c, r) = Store.shared.locate(id) else { NSSound.beep(); return }
        columns[c].select(row: r, focus: true)
    }

    // MARK: - Mutations

    func moveTask(_ id: UUID, to column: Int, row: Int) {
        guard let old = Store.shared.locate(id), let result = Store.shared.move(id, to: column, row: row) else { return }
        if old.column == column {
            columns[column].rowMoved(from: old.row, to: result.row)
        } else {
            columns[old.column].rowRemoved(old.row)
            columns[column].rowInserted(result.row)
        }
        columns[column].select(row: result.row, focus: true)
    }

    /// Creates a task from note text (a dropped note or a selection); the note itself is kept.
    @discardableResult
    func createTask(fromNote text: String, column c: Int, row: Int, focus: Bool = true) -> Bool {
        let parts = Store.taskParts(fromNote: text)
        guard !parts.title.isEmpty else { return false }
        onAdd?()
        Store.shared.insert(TaskItem(title: parts.title, detail: parts.detail), column: c, row: row)
        columns[c].reload()
        columns[c].select(row: min(row, columns[c].table.numberOfRows - 1), focus: focus)
        return true
    }

    /// Adds tasks to the top of Todo, in their order. One ⌘Z takes them all away again.
    func createTasks(_ tasks: [TaskItem]) {
        onAdd?()
        for task in tasks.reversed() { Store.shared.insert(task, column: 0, row: 0) }
        columns[0].reload()
        columns[0].table.scrollRowToVisible(0)
        undoManager?.registerUndo(withTarget: self) { board in
            for task in tasks {
                if let (c, r) = Store.shared.locate(task.id) { Store.shared.remove(column: c, row: r) }
            }
            board.columns.forEach { $0.reload() }
        }
        undoManager?.setActionName("Create Tasks")
    }

    /// The tasks "Mark all done" would move: all in Todo and In Progress, except those the search hides.
    private var unfinished: [(column: Int, row: Int, id: UUID)] {
        columns.prefix(2).flatMap { col in
            Store.shared.columns[col.index].enumerated()
                .filter { !col.table.hiddenRowIndexes.contains($0.offset) }
                .map { (col.index, $0.offset, $0.element.id) }
        }
    }

    /// The button is only there while there's something to mark.
    func updateMarkAllDone() {
        if columns.count == 3 { columns[2].canMarkAllDone = !unfinished.isEmpty }
    }

    /// Moves every task to Done. One ⌘Z puts them all back where they were.
    func markAllDone() {
        let moved = unfinished
        guard !moved.isEmpty else { return }
        Store.shared.markDone(moved.map(\.id))
        columns.forEach { $0.reload() }
        columns[2].table.scrollRowToVisible(0)
        undoManager?.registerUndo(withTarget: self) { board in
            // Top to bottom, so each lands in its old row. Those moved out of Done meanwhile stay where they are.
            for task in moved where Store.shared.locate(task.id)?.column == 2 {
                _ = Store.shared.move(task.id, to: task.column, row: task.row)
            }
            board.columns.forEach { $0.reload() }
        }
        undoManager?.setActionName("Mark All Done")
    }

    // MARK: - Images

    /// Files dropped on a column that aren't images; they open as notes, as anywhere else.
    var onDropFiles: (([URL]) -> Void)?

    /// Images go onto the task they were dropped on, or onto a new one. Anything else is handed on.
    func dropFiles(_ urls: [URL], on id: UUID?, column: Int) {
        let others = urls.filter { !Images.isImage($0) }
        if !others.isEmpty { onDropFiles?(others) }
        guard others.count < urls.count else { return }
        popover?.close() // it would save the description without the images
        let (names, errors) = Images.addAll(urls.filter(Images.isImage))
        Files.showErrors(errors, in: window)
        guard !names.isEmpty else { return }
        let images = names.map(Images.reference).joined(separator: "\n")
        if let id {
            guard let (c, r) = Store.shared.locate(id) else { return }
            let old = Store.shared.columns[c][r].detail
            setDetail(old.isEmpty ? images : old + "\n" + images, of: id)
            undoManager?.registerUndo(withTarget: self) { $0.setDetail(old, of: id) }
            undoManager?.setActionName("Add Image")
        } else {
            onAdd?()
            Store.shared.insert(TaskItem(title: "", detail: images), column: column, row: 0)
            columns[column].reload()
            // Once the drag is over: open it to be named.
            DispatchQueue.main.async { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.edit(column: column, row: 0)
            }
        }
    }

    private func setDetail(_ detail: String, of id: UUID) {
        guard let (c, r) = Store.shared.locate(id) else { return }
        let task = Store.shared.columns[c][r]
        _ = Store.shared.update(id, title: task.title, detail: detail, priority: task.priority)
        columns[c].rowChanged(r)
        columns[c].select(row: r, focus: false)
    }

    /// Picks image files to add to a task.
    func chooseImages(for id: UUID, column: Int) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.dropFiles(panel.urls, on: id, column: column) }
        }
    }

    func archive(column c: Int, row: Int) {
        Store.shared.archiveTask(column: c, row: row)
        columns[c].select(row: min(row, columns[c].table.numberOfRows - 1), focus: false)
    }

    func archiveDone() { Store.shared.archiveDone() }

    /// Moves the task to the archive; ⌘Z brings it back where it was.
    func delete(column c: Int, row: Int) {
        let id = Store.shared.columns[c][row].id
        Store.shared.deleteTask(column: c, row: row)
        columns[c].select(row: min(row, columns[c].table.numberOfRows - 1), focus: false)
        undoManager?.registerUndo(withTarget: self) { board in
            // Not if it was restored or deleted for good in the archive meanwhile.
            guard let i = Store.shared.archive.firstIndex(where: { $0.task.id == id }) else { return }
            Store.shared.restoreArchived(at: i, row: row)
            board.columns[c].select(row: row, focus: true)
        }
        undoManager?.setActionName("Delete Task")
    }

    // MARK: - Editing

    func edit(column c: Int, row: Int, focusDetail: Bool = false) {
        guard row >= 0, row < Store.shared.columns[c].count else { return }
        popover?.close()

        let editor = TaskEditor(task: Store.shared.columns[c][row], focusDetail: focusDetail)
        editor.onCommit = { [weak self] id, title, detail, priority in
            if Store.shared.update(id, title: title, detail: detail, priority: priority) != nil, let (c, r) = Store.shared.locate(id) {
                self?.columns[c].rowChanged(r)
            }
        }
        editor.onClose = { [weak self] in self?.popover = nil }

        let p = NSPopover()
        p.behavior = .transient
        p.animates = false
        p.contentViewController = editor
        p.delegate = editor
        editor.popover = p
        popover = p

        let table = columns[c].table
        table.scrollRowToVisible(row)
        p.show(relativeTo: table.rect(ofRow: row), of: table, preferredEdge: .maxX)
    }
}
