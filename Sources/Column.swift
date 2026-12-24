import AppKit

final class ColumnView: FlippedView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let index: Int
    unowned let board: BoardView
    let table = CardTableView()
    let addField = NSTextField.bareInput(font: .systemFont(ofSize: 13))
    private let scroll = NSScrollView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    /// In Done only.
    private let markAllButton = NSButton()
    var canMarkAllDone = false { didSet { markAllButton.isHidden = !canMarkAllDone } }
    /// Text typed in the add field but not added yet, by workspace.
    private var drafts: [String: String] = [:]

    private var tasks: [TaskItem] { Store.shared.columns[index] }

    init(index: Int, board: BoardView) {
        self.index = index
        self.board = board
        super.init(frame: .zero)

        titleLabel.attributedStringValue = Theme.headerString(Store.columnTitles[index])
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right
        addSubview(titleLabel)
        addSubview(countLabel)

        if isDoneColumn {
            markAllButton.isBordered = false
            markAllButton.isHidden = true
            markAllButton.refusesFirstResponder = true
            markAllButton.toolTip = "Move all tasks in Todo and In Progress to Done"
            markAllButton.setAccessibilityLabel("Mark all done")
            markAllButton.target = self
            markAllButton.action = #selector(markAllClicked)
            addSubview(markAllButton)
        }

        addField.placeholderAttributedString = NSAttributedString(string: "+  Add task", attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.placeholderTextColor,
        ])
        addField.delegate = self
        addSubview(addField)

        table.configureAsPlainList()
        table.column = self
        table.allowsTypeSelect = false
        table.registerForDraggedTypes([.claymoreTask, .claymoreNote] + Files.dragTypes)
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        scroll.documentView = table
        scroll.configurePlain()
        addSubview(scroll)

        updateCount()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout & drawing

    private var inputRect: NSRect { NSRect(x: 8, y: 36, width: bounds.width - 16, height: 30) }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let w = bounds.width
        titleLabel.frame = NSRect(x: 28, y: 12, width: w - 76, height: 16)
        countLabel.frame = NSRect(x: w - 52, y: 12, width: 38, height: 16)
        if isDoneColumn { layOutMarkAll() }
        let input = inputRect
        addField.frame = NSRect(x: input.minX + 10, y: input.minY + 7, width: input.width - 20, height: 17)
        scroll.frame = NSRect(x: 6, y: input.maxY + 6, width: w - 12, height: max(0, bounds.height - input.maxY - 10))
    }

    /// Left of the count: a check mark, with the words next to it if the column is wide enough.
    private func layOutMarkAll() {
        let text = NSAttributedString(string: "Mark all done", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let right = bounds.width - 40, titleEnd: CGFloat = 76
        let wide = ceil(text.size().width) + 22
        let showsText = right - wide >= titleEnd
        markAllButton.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Mark all done")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        markAllButton.contentTintColor = .secondaryLabelColor
        markAllButton.attributedTitle = showsText ? text : NSAttributedString()
        markAllButton.imagePosition = showsText ? .imageLeading : .imageOnly
        let width = showsText ? wide : 22
        markAllButton.frame = NSRect(x: right - width, y: 9, width: width, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.columnBG.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        Theme.accents[index].setFill()
        NSBezierPath(ovalIn: NSRect(x: 14, y: 16, width: 8, height: 8)).fill()
        Theme.inputBG.setFill()
        NSBezierPath(roundedRect: inputRect, xRadius: 8, yRadius: 8).fill()

        let placeholder = tasks.isEmpty ? (index == 0 ? "Nothing to do 🎉" : "Drop tasks here")
            : table.hiddenRowIndexes.count == tasks.count ? "No matches" : nil
        if let placeholder {
            let s = NSAttributedString(string: placeholder, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ])
            let size = s.size()
            s.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: inputRect.maxY + 28))
        }
    }

    // MARK: - Data

    /// Shows the open workspace's tasks instead of those of `old`.
    func loadStore(leaving old: String) {
        if addField.currentEditor() != nil { window?.makeFirstResponder(nil) }
        drafts[old] = addField.stringValue
        addField.stringValue = drafts[Store.shared.workspace] ?? ""
        table.deselectAll(nil)
        reload()
        if table.numberOfRows > 0 { table.scrollRowToVisible(0) }
    }

    func reload() {
        table.reloadData() // also unhides every row
        applySearch()
    }

    // One card changed: the others keep their views and heights.

    func rowRemoved(_ row: Int) { changeRows(to: tasks.count) { table.removeRows(at: IndexSet(integer: row), withAnimation: []) } }
    func rowInserted(_ row: Int) { changeRows(to: tasks.count) { table.insertRows(at: IndexSet(integer: row), withAnimation: []) } }
    func rowMoved(from: Int, to: Int) { changeRows(to: tasks.count) { table.moveRow(at: from, to: to) } }

    func rowChanged(_ row: Int) {
        changeRows(to: tasks.count) {
            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }
    }

    private func changeRows(to count: Int, _ change: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.beginUpdates()
            change()
            table.endUpdates()
        }
        // Out of step with the store, e.g. after a change from outside: start over.
        if table.numberOfRows == count { applySearch() } else { reload() }
    }

    /// Hides the cards the search doesn't match. Rows keep their indexes, so every row-based action still works.
    func applySearch() {
        // Row indexes below must match the store's; a reload re-applies the search.
        guard table.numberOfRows == tasks.count else { reload(); return }
        let hidden = Search.isActive
            ? IndexSet(tasks.indices.filter { !Search.matches(folded: Store.shared.searchText(of: tasks[$0])) })
            : IndexSet()
        let current = table.hiddenRowIndexes
        if hidden != current {
            table.unhideRows(at: current.subtracting(hidden), withAnimation: [])
            table.hideRows(at: hidden.subtracting(current), withAnimation: [])
            if hidden.contains(table.selectedRow) { table.deselectAll(nil) }
        }
        updateCount()
        needsDisplay = true
    }

    /// First card the search leaves visible.
    var firstVisibleRow: Int? {
        (0..<table.numberOfRows).first { !table.hiddenRowIndexes.contains($0) }
    }

    private func updateCount() {
        let shown = tasks.count - table.hiddenRowIndexes.count
        countLabel.stringValue = shown == 0 ? "" : "\(shown)"
        if !isDoneColumn { board.updateMarkAllDone() }
    }

    func select(row: Int, focus: Bool) {
        guard row >= 0, row < table.numberOfRows else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if focus { window?.makeFirstResponder(table) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tasks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let card = tableView.reusableView(CardView.reuseID) { CardView() }
        card.task = tasks[row]
        card.isDone = index == 2
        card.needsDisplay = true
        return card
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRowView() }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        CardView.height(for: tasks[row], width: tableView.bounds.width)
    }

    // MARK: - Drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(tasks[row].id.uuidString, forType: .claymoreTask)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard let type = info.draggingPasteboard.availableType(from: [.claymoreTask, .claymoreNote]) else {
            guard Files.canReceive(info.draggingPasteboard) else { return [] }
            // An image goes onto the card under the mouse, or the whole column for a new one.
            tableView.setDropRow(tableView.row(at: tableView.convert(info.draggingLocation, from: nil)), dropOperation: .on)
            return .copy
        }
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }
        return type == .claymoreNote ? .copy : .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let pb = info.draggingPasteboard
        if pb.availableType(from: [.claymoreTask, .claymoreNote]) == nil {
            let id = dropOperation == .on && tasks.indices.contains(row) ? tasks[row].id : nil
            return Files.receive(pb) { [weak self] urls in
                if let self { board.dropFiles(urls, on: id, column: index) }
            }
        }
        if let note = pb.string(forType: .claymoreNote) {
            return board.createTask(fromNote: note, column: index, row: row)
        }
        guard let s = pb.string(forType: .claymoreTask), let id = UUID(uuidString: s) else { return false }
        board.moveTask(id, to: index, row: row)
        return true
    }

    // MARK: - Actions

    @objc private func doubleClicked() {
        if table.clickedRow >= 0 { board.edit(column: index, row: table.clickedRow) } else { focusAddField() }
    }

    func editSelected() {
        if table.selectedRow >= 0 { board.edit(column: index, row: table.selectedRow) }
    }

    /// ⌘V on a selected card adds the copied image to it.
    func pasteImages(from pb: NSPasteboard) -> Bool {
        guard table.selectedRow >= 0, Images.canPaste(from: pb) else { return false }
        let id = tasks[table.selectedRow].id
        return Files.receive(pb) { [weak self] urls in
            if let self { board.dropFiles(urls, on: id, column: index) }
        }
    }

    func deleteSelected() {
        if table.selectedRow >= 0 { board.delete(column: index, row: table.selectedRow) }
    }

    func shiftSelected(_ delta: Int) {
        let target = index + delta
        guard table.selectedRow >= 0, (0..<3).contains(target) else { return }
        board.moveTask(tasks[table.selectedRow].id, to: target, row: 0)
    }

    func focusNeighbor(_ delta: Int) { board.focus(column: index + delta) }

    func focusAddField() { window?.makeFirstResponder(addField) }

    // MARK: - Quick add field

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let title = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return true }
            addField.stringValue = ""
            board.onAdd?()
            Store.shared.add(title, to: index)
            reload()
            // ⌘↩ adds and opens the editor to write a description.
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                board.edit(column: index, row: 0, focusDetail: true)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            addField.stringValue = ""
            board.focus(column: index)
            return true
        case #selector(NSResponder.moveDown(_:)):
            if !tasks.isEmpty { select(row: max(0, table.selectedRow), focus: true) }
            return true
        default:
            return false
        }
    }

    // MARK: - Context menu

    private var isDoneColumn: Bool { index == 2 }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        if row >= 0 {
            menu.addItem(withTitle: "Edit", action: #selector(menuEdit), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Add Image…", action: #selector(menuAddImage), keyEquivalent: "").target = self
            menu.addItem(.separator())
            for c in 0..<3 where c != index {
                let item = menu.addItem(withTitle: "Move to \(Store.columnTitles[c])", action: #selector(menuMove(_:)), keyEquivalent: "")
                item.target = self
                item.tag = c
            }
            if let move = WorkspaceMenu.moveItem(target: self, action: #selector(menuMoveToWorkspace(_:))) { menu.addItem(move) }
            menu.addItem(.separator())
            if isDoneColumn {
                menu.addItem(withTitle: "Archive", action: #selector(menuArchive), keyEquivalent: "").target = self
                menu.addItem(.separator())
            }
            menu.addItem(InfoMenu.item(created: tasks[row].created, edited: tasks[row].edited))
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete", action: #selector(menuDelete), keyEquivalent: "").target = self
        }
        // Right-click anywhere in Done (card or empty space) to clear it.
        if isDoneColumn && !tasks.isEmpty {
            if row >= 0 { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Archive All Done Tasks", action: #selector(menuArchiveAll), keyEquivalent: "").target = self
        }
    }

    @objc private func markAllClicked() { board.markAllDone() }
    @objc private func menuMoveToWorkspace(_ sender: NSMenuItem) {
        guard table.clickedRow >= 0, let workspace = WorkspaceMenu.workspace(of: sender) else { return }
        board.move(column: index, row: table.clickedRow, to: workspace)
    }
    @objc private func menuArchive() { board.archive(column: index, row: table.clickedRow) }
    @objc private func menuArchiveAll() { board.archiveDone() }

    @objc private func menuEdit() { board.edit(column: index, row: table.clickedRow) }
    @objc private func menuAddImage() { board.chooseImages(for: tasks[table.clickedRow].id, column: index) }
    @objc private func menuMove(_ sender: NSMenuItem) { board.moveTask(tasks[table.clickedRow].id, to: sender.tag, row: 0) }
    @objc private func menuDelete() { board.delete(column: index, row: table.clickedRow) }
}
