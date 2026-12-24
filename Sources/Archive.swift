import AppKit

/// The archive, shown over the board and notes: deleted notes, and deleted or archived tasks, on the left, the selected one
/// on the right. Deleting something here is permanent.
final class ArchiveView: FlippedView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextViewDelegate {
    enum Section: Int { case notes, tasks }

    var onClose: (() -> Void)?
    /// A note went back to the note list.
    var onNoteRestored: (() -> Void)?

    private(set) var section = Section.notes
    /// Indexes into the store's archive, filtered by the search.
    private var rows: [Int] = []

    private let tabs = NSSegmentedControl(labels: ["Notes", "Tasks"], trackingMode: .selectOne, target: nil, action: nil)
    let list = ArchiveTableView()
    private let listScroll = NSScrollView()
    private let deleteAllButton = FlatButton(title: "Delete All…", style: .quiet)
    private let titleLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let restoreButton = FlatButton(title: "Restore", style: .prominent)
    private let deleteButton = FlatButton(title: "Delete", style: .destructive)
    private let textScroll = EditorTextView.scrollableTextView()
    private var textView: EditorTextView { textScroll.documentView as! EditorTextView }
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyText = NSTextField(labelWithString: "")

    private static let listWidth: CGFloat = 300
    private static let headerHeight: CGFloat = 64

    override init(frame: NSRect) {
        super.init(frame: frame)

        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(tabChanged)

        list.configureAsPlainList()
        list.archive = self
        list.rowHeight = 54
        list.dataSource = self
        list.delegate = self
        let menu = NSMenu()
        menu.delegate = self
        list.menu = menu
        listScroll.documentView = list
        listScroll.configurePlain()

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        infoLabel.font = .systemFont(ofSize: 12)
        infoLabel.textColor = .secondaryLabelColor

        textView.configurePlainText()
        textView.isEditable = false
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.delegate = self
        textScroll.configurePlain()

        emptyIcon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.textColor = .secondaryLabelColor
        emptyText.font = .systemFont(ofSize: 13)
        emptyText.textColor = .tertiaryLabelColor
        for label in [emptyTitle, emptyText] { label.alignment = .center }

        for (button, action) in [(restoreButton, #selector(restoreSelected)), (deleteButton, #selector(deleteSelected)),
                                 (deleteAllButton, #selector(deleteAll))] {
            button.target = self
            button.action = action
        }
        for view in [tabs, listScroll, deleteAllButton, titleLabel, infoLabel, restoreButton, deleteButton, textScroll,
                     emptyIcon, emptyTitle, emptyText] { addSubview(view) }

        for name in [Store.archiveDidChange, Store.noteArchiveDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                if let self, superview != nil { reload(select: list.selectedRow) }
            }
        }
        resizeSubviews(withOldSize: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout & drawing

    private var listPanel: NSRect {
        NSRect(x: 12, y: Theme.topInset, width: Self.listWidth, height: max(0, bounds.height - Theme.topInset - 12))
    }

    private var detailPanel: NSRect {
        let x = listPanel.maxX + 10
        return NSRect(x: x, y: listPanel.minY, width: max(0, bounds.width - x - 12), height: listPanel.height)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let left = listPanel, right = detailPanel
        tabs.frame = NSRect(x: left.minX + 10, y: left.minY + 10, width: left.width - 20, height: 24)
        let listTop = left.minY + 44, footer: CGFloat = 40
        listScroll.frame = NSRect(x: left.minX, y: listTop, width: left.width, height: max(0, left.maxY - listTop - footer))
        deleteAllButton.frame = NSRect(x: left.minX + 10, y: left.maxY - 33, width: left.width - 20, height: 26)

        let buttonY = right.minY + (Self.headerHeight - 28) / 2
        deleteButton.frame = NSRect(x: right.maxX - 16 - 74, y: buttonY, width: 74, height: 28)
        restoreButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: buttonY, width: 80, height: 28)
        let textWidth = max(0, restoreButton.frame.minX - 16 - right.minX - 20)
        titleLabel.frame = NSRect(x: right.minX + 20, y: right.minY + 13, width: textWidth, height: 21)
        infoLabel.frame = NSRect(x: right.minX + 20, y: right.minY + 35, width: textWidth, height: 16)
        let textTop = right.minY + Self.headerHeight + 1
        textScroll.frame = NSRect(x: right.minX, y: textTop, width: right.width, height: max(0, right.maxY - textTop - 8))

        let midY = floor(right.midY) - 50
        emptyIcon.frame = NSRect(x: right.midX - 32, y: midY, width: 64, height: 52)
        emptyTitle.frame = NSRect(x: right.minX, y: midY + 62, width: right.width, height: 20)
        emptyText.frame = NSRect(x: right.minX, y: midY + 86, width: right.width, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.windowBG.setFill()
        dirtyRect.fill()
        Theme.columnBG.setFill()
        NSBezierPath(roundedRect: listPanel, xRadius: 12, yRadius: 12).fill()
        let right = detailPanel
        Theme.notesBG.setFill()
        NSBezierPath(roundedRect: right, xRadius: 12, yRadius: 12).fill()
        if !rows.isEmpty {
            Theme.cardBorder.setFill()
            NSRect(x: right.minX + 20, y: right.minY + Self.headerHeight, width: right.width - 36, height: 1).fill()
        }
    }

    // Keep clicks on empty space from reaching what's underneath.
    override func mouseDown(with event: NSEvent) {}

    // MARK: - Contents

    private var count: Int { section == .notes ? Store.shared.archivedNotes.count : Store.shared.archive.count }

    func show(_ section: Section) {
        self.section = section
        tabs.selectedSegment = section.rawValue
        reload(select: 0)
    }

    /// Shows one item, if it's still here.
    func show(_ section: Section, selecting id: UUID) {
        show(section)
        let store = Store.shared
        let row = rows.firstIndex { (section == .notes ? store.archivedNotes[$0].note.id : store.archive[$0].task.id) == id }
        if let row { reload(select: row) } else { NSSound.beep() }
    }

    @objc private func tabChanged() {
        show(Section(rawValue: tabs.selectedSegment) ?? .notes)
        window?.makeFirstResponder(list)
    }

    func applySearch() { reload(select: 0) }

    /// Rebuilds the list, keeping the selection at `row` as far as there are rows.
    private func reload(select row: Int) {
        let store = Store.shared
        for (i, (name, n)) in [("Notes", store.archivedNotes.count), ("Tasks", store.archive.count)].enumerated() {
            tabs.setLabel(n == 0 ? name : "\(name)  \(n)", forSegment: i)
        }
        rows = (0..<count).filter { i in
            guard Search.isActive else { return true }
            if section == .tasks { return Search.matches(store.archive[i].task.title, Images.strip(store.archive[i].task.detail)) }
            let note = store.archivedNotes[i].note
            return Search.matches(folded: Search.fold(note.title) + "\n" + store.searchText(ofNote: note.id))
        }
        list.reloadData()
        if !rows.isEmpty {
            let row = max(0, min(row, rows.count - 1))
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            list.scrollRowToVisible(row)
        }
        deleteAllButton.isHidden = count == 0 || Search.isActive // never delete more than what's listed
        showSelected()
        needsDisplay = true
    }

    private var selected: Int? { rows.indices.contains(list.selectedRow) ? rows[list.selectedRow] : nil }

    private func title(_ i: Int) -> String {
        let title = section == .notes ? Store.shared.archivedNotes[i].note.title : Store.shared.archive[i].task.title
        return title.isEmpty ? "Untitled" : title
    }

    private func info(_ i: Int) -> String {
        section == .notes ? "Deleted " + Dates.text(Store.shared.archivedNotes[i].deleted).lowercasedFirst
            : (Store.shared.archive[i].deleted == true ? "Deleted " : "Archived ")
                + Dates.text(Store.shared.archive[i].archived).lowercasedFirst
    }

    private func showSelected() {
        let isEmpty = selected == nil
        for view in [titleLabel, infoLabel, restoreButton, deleteButton, textScroll] { view.isHidden = isEmpty }
        for view in [emptyIcon, emptyTitle, emptyText] { view.isHidden = !isEmpty }
        guard let i = selected else {
            let searching = count > 0
            emptyIcon.image = NSImage(systemSymbolName: searching ? "magnifyingglass" : "archivebox", accessibilityDescription: nil)
            emptyTitle.stringValue = searching ? "No matches" : section == .notes ? "No deleted notes" : "No tasks here"
            emptyText.stringValue = searching ? "Nothing in this part of the archive matches the search."
                : section == .notes ? "Notes you delete come here first, so you can bring them back."
                : "Tasks you delete, or archive from Done, come here."
            return
        }
        titleLabel.stringValue = title(i)
        infoLabel.stringValue = info(i)
        var text = "", attributes = NotesView.textAttributes
        if section == .notes {
            let saved = Store.shared.savedText(Store.shared.archivedNotes[i].note.id)
            text = saved ?? "This note can’t be read right now. Its file is left as it is."
            if saved == nil { attributes[.foregroundColor] = NSColor.tertiaryLabelColor }
        } else {
            let task = Store.shared.archive[i].task
            if task.priority != .none { infoLabel.stringValue += "  ·  \(task.priority.title) priority" }
            text = task.detail.isEmpty ? "No description" : task.detail
            if task.detail.isEmpty { attributes[.foregroundColor] = NSColor.tertiaryLabelColor }
        }
        textView.textStorage?.setAttributedString(Images.render(text, attributes))
        textView.styleChecklists()
        textView.scroll(.zero)
    }

    // MARK: - Actions

    @objc func restoreSelected() {
        guard let i = selected else { return }
        if section == .notes {
            Store.shared.restoreArchivedNote(Store.shared.archivedNotes[i].note.id, at: 0)
            onNoteRestored?()
        } else {
            Store.shared.restoreArchived(at: i)
        }
    }

    @objc func deleteSelected() {
        guard let i = selected else { return }
        // Remember what was asked about: the list may change while the question is up.
        let noteID = section == .notes ? Store.shared.archivedNotes[i].note.id : nil
        let taskID = section == .tasks ? Store.shared.archive[i].task.id : nil
        confirm("Delete “\(title(i))” permanently?", button: "Delete") {
            if let noteID { Store.shared.deleteArchivedNotes([noteID]) }
            if let i = Store.shared.archive.firstIndex(where: { $0.task.id == taskID }) { Store.shared.deleteArchived(at: i) }
        }
    }

    @objc private func deleteAll() {
        let section = section, n = count
        guard n > 0 else { return }
        let what = section == .notes ? (n == 1 ? "the deleted note" : "all \(n) deleted notes") : (n == 1 ? "the archived task" : "all \(n) archived tasks")
        let ids = Store.shared.archivedNotes.map(\.note.id)
        confirm("Delete \(what) permanently?", button: "Delete All") {
            if section == .notes { Store.shared.deleteArchivedNotes(ids) } else { Store.shared.deleteAllArchivedTasks() }
        }
    }

    private func confirm(_ message: String, button: String, _ action: @escaping () -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = "This can’t be undone."
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { action() }
            if let self, superview != nil { window.makeFirstResponder(list) }
        }
    }

    func close() { onClose?() }

    // esc in the text closes the archive too.
    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.cancelOperation(_:)) else { return false }
        close()
        return true
    }

    // MARK: - List

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.reusableView(ArchiveCell.reuseID) { ArchiveCell() }
        cell.title = title(rows[row])
        cell.info = info(rows[row])
        cell.needsDisplay = true
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) { showSelected() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard list.clickedRow >= 0 else { return }
        list.selectRowIndexes(IndexSet(integer: list.clickedRow), byExtendingSelection: false)
        menu.addItem(withTitle: section == .notes ? "Restore" : "Restore to \(Store.columnTitles[selected.flatMap { Store.shared.archive[$0].column } ?? 2])", action: #selector(restoreSelected), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete Permanently…", action: #selector(deleteSelected), keyEquivalent: "").target = self
    }
}

private extension String {
    /// "Today at 14:03" → "today at 14:03", after "Deleted".
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

final class ArchiveTableView: NSTableView {
    weak var archive: ArchiveView?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: archive?.deleteSelected() // delete, fwd-delete
        case 53: archive?.close()               // esc
        default: super.keyDown(with: event)
        }
    }
}

/// One archived note or task: title, and when it got here.
final class ArchiveCell: NSView {
    static let reuseID = NSUserInterfaceItemIdentifier("archived")
    var title = ""
    var info = ""

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let selected = isInSelectedRow
        let rect = bounds.insetBy(dx: 10, dy: 3)
        Draw.roundedBox(rect, radius: 8, fill: selected ? Theme.card : .clear,
                        stroke: selected ? .controlAccentColor : Theme.cardBorder)
        let width = rect.width - 24
        Draw.text(title, in: NSRect(x: rect.minX + 12, y: rect.minY + 7, width: width, height: 17),
                  [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
        Draw.text(info, in: NSRect(x: rect.minX + 12, y: rect.minY + 25, width: width, height: 15),
                  [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
    }
}

/// Opens and closes the archive; sits in the title bar strip, drawn like the search box.
final class ArchiveButton: NSButton {
    var isOpen = false { didSet { update() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        refusesFirstResponder = true
        toolTip = "Archive (⇧⌘A)"
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func update() {
        image = NSImage(systemSymbolName: isOpen ? "archivebox.fill" : "archivebox", accessibilityDescription: "Archive")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        contentTintColor = isOpen ? .controlAccentColor : .secondaryLabelColor
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        Draw.roundedBox(bounds, radius: 8, fill: isHighlighted ? Theme.card : Theme.inputBG,
                        stroke: isOpen ? .controlAccentColor : Theme.cardBorder)
        super.draw(dirtyRect)
    }
}

/// A flat rounded text button in the app's style.
final class FlatButton: NSButton {
    enum Style { case prominent, destructive, quiet }
    private let style: Style

    init(title: String, style: Style) {
        self.style = style
        super.init(frame: .zero)
        isBordered = false
        refusesFirstResponder = true
        let color: NSColor = switch style {
        case .prominent: .white
        case .destructive: .systemRed
        case .quiet: .secondaryLabelColor
        }
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: color, .paragraphStyle: center,
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let pressed: CGFloat = isHighlighted ? 0.75 : 1
        switch style {
        case .prominent:
            let fill = NSColor.controlAccentColor.withAlphaComponent(pressed)
            Draw.roundedBox(bounds, radius: 7, fill: fill, stroke: .clear)
        case .destructive:
            Draw.roundedBox(bounds, radius: 7, fill: NSColor.systemRed.withAlphaComponent(isHighlighted ? 0.25 : 0.12), stroke: .clear)
        case .quiet:
            if isHighlighted { Draw.roundedBox(bounds, radius: 7, fill: Theme.inputBG, stroke: .clear) }
        }
        super.draw(dirtyRect)
    }
}
