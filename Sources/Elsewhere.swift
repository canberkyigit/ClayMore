import AppKit

/// A note or task the search found outside the open board and note list.
struct FoundItem {
    enum Kind { case note, task }

    let kind: Kind
    let archived: Bool
    let workspace: Workspace
    let id: UUID
    let title: String
    /// Without images. The first line is the title.
    let text: String
    let folded: String
}

/// Searches the other workspaces, and every archive. All of it is read when a search begins, off the main thread and
/// without changing anything, and let go when the search ends.
final class Elsewhere {
    /// Called on the main thread with what matches, and the words it was for.
    var onResults: (([FoundItem], [String]) -> Void)?

    private let queue = DispatchQueue(label: "claymore.elsewhere", qos: .userInitiated)
    private var items: [FoundItem] = [] // only on `queue`
    private var isLoaded = false
    private let lock = NSLock()
    private var latest = 0

    /// What there is to read; the open workspace's archive as it is now, if that's known.
    private struct Source {
        let workspace: Workspace
        let isOpen: Bool
        var tasks: [ArchivedTask]?
        var notes: [ArchivedNote]?
    }

    func search(_ terms: [String]) {
        let number = lock.withLock { latest += 1; return latest }
        guard !terms.isEmpty else {
            isLoaded = false
            queue.async { self.items = [] }
            onResults?([], [])
            return
        }
        if !isLoaded {
            isLoaded = true
            let open = Workspaces.shared.current.id, known = Store.shared.knownArchive
            let sources = Workspaces.shared.all.map {
                $0.id == open ? Source(workspace: $0, isOpen: true, tasks: known.tasks, notes: known.notes) : Source(workspace: $0, isOpen: false)
            }
            queue.async { self.items = Self.read(sources) }
        }
        queue.async { [weak self] in
            guard let self, lock.withLock({ self.latest }) == number else { return } // more has been typed
            let found = items.filter { Search.matches(folded: $0.folded, terms: terms) }
            DispatchQueue.main.async {
                if self.lock.withLock({ self.latest }) == number { self.onResults?(found, terms) }
            }
        }
    }

    /// Something moved or was archived: read it all again.
    func invalidate() { isLoaded = false }

    // MARK: - Reading

    private struct Seed {
        let kind: FoundItem.Kind, archived: Bool, workspace: Workspace, id: UUID, title: String
        /// Its text, or where that is.
        let text: String?, url: URL?
    }

    /// In the order they're listed: the other workspaces, this one's archive, the other archives.
    private static func read(_ sources: [Source]) -> [FoundItem] {
        func list<T: Decodable>(_ type: T.Type, _ source: Source, _ file: String) -> T? {
            let url = Workspaces.shared.folder(source.workspace.id).appendingPathComponent(file)
            return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        func seed(_ note: NoteMeta, _ source: Source, archived: Bool) -> Seed {
            Seed(kind: .note, archived: archived, workspace: source.workspace, id: note.id, title: note.title, text: nil,
                 url: Workspaces.shared.folder(source.workspace.id).appendingPathComponent("notes/\(note.id.uuidString).txt"))
        }
        func seed(_ task: TaskItem, _ source: Source, archived: Bool) -> Seed {
            Seed(kind: .task, archived: archived, workspace: source.workspace, id: task.id, title: task.title,
                 text: task.title + "\n" + task.detail, url: nil)
        }
        func archive(_ source: Source) -> [Seed] {
            (source.notes ?? list([ArchivedNote].self, source, "archived-notes.json") ?? []).map { seed($0.note, source, archived: true) }
                + (source.tasks ?? list([ArchivedTask].self, source, "archive.json") ?? []).map { seed($0.task, source, archived: true) }
        }
        let others = sources.filter { !$0.isOpen }
        var seeds: [Seed] = []
        for source in others {
            seeds += (list([NoteMeta].self, source, "notes.json") ?? []).map { seed($0, source, archived: false) }
            seeds += (list([[TaskItem]].self, source, "board.json") ?? []).joined().map { seed($0, source, archived: false) }
        }
        for source in sources.filter(\.isOpen) + others { seeds += archive(source) }

        var found = [FoundItem?](repeating: nil, count: seeds.count)
        let lock = NSLock(), batch = 32
        DispatchQueue.concurrentPerform(iterations: (seeds.count + batch - 1) / batch) { n in
            autoreleasepool {
                let range = (n * batch)..<min(seeds.count, (n + 1) * batch)
                let some = range.map { item(seeds[$0]) }
                lock.withLock { found.replaceSubrange(range, with: some) }
            }
        }
        return found.compactMap { $0 }
    }

    private static func item(_ seed: Seed) -> FoundItem? {
        var text = seed.text ?? ""
        // A huge opened file goes by its title.
        if let url = seed.url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000,
           let data = try? Data(contentsOf: url) { text = String(decoding: data, as: UTF8.self) }
        text = Images.strip(text)
        guard !seed.title.isEmpty || text.contains(where: { !$0.isWhitespace }) else { return nil }
        return FoundItem(kind: seed.kind, archived: seed.archived, workspace: seed.workspace, id: seed.id, title: seed.title,
                         text: text, folded: Search.fold(seed.title + "\n" + text))
    }
}

/// What the search found elsewhere, below the notes it found here, grouped by where it is.
final class ElsewhereList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    enum Row {
        case header(String)
        case item(FoundItem)
    }

    let table = ElsewhereTableView()
    private(set) var rows: [Row] = []
    private var terms: [String] = []
    var onOpen: ((FoundItem) -> Void)?

    static let headerHeight: CGFloat = 28

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.configureAsPlainList()
        table.owner = self
        table.rowHeight = NoteCell.tallRow
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        documentView = table
        configurePlain()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ items: [FoundItem], terms: [String]) {
        guard !items.isEmpty || !rows.isEmpty else { return }
        self.terms = terms
        rows = []
        var last: String?
        for item in items {
            let place = Self.place(item)
            if place != last { rows.append(.header(place)) }
            last = place
            rows.append(.item(item))
        }
        table.reloadData()
        table.scroll(.zero)
    }

    /// "İş", "Archive" for the open workspace's, "İş · Archive" for another's.
    static func place(_ item: FoundItem) -> String {
        guard item.archived else { return item.workspace.name }
        return item.workspace.id == Workspaces.shared.current.id ? "Archive" : "\(item.workspace.name) · Archive"
    }

    var contentHeight: CGFloat {
        rows.reduce(0) { height, row in if case .header = row { height + Self.headerHeight } else { height + NoteCell.tallRow } }
    }

    /// Moves the keyboard to the first result.
    func focusFirst() -> Bool {
        guard rows.count > 1 else { return false }
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        return window?.makeFirstResponder(table) == true
    }

    @objc private func clicked() { open(row: table.clickedRow) }

    func open(row: Int) {
        if rows.indices.contains(row), case .item(let item) = rows[row] { onOpen?(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { Self.headerHeight } else { NoteCell.tallRow }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let place):
            let cell = tableView.reusableView(ElsewhereHeader.reuseID) { ElsewhereHeader() }
            cell.text = place
            cell.needsDisplay = true
            return cell
        case .item(let item):
            let cell = tableView.reusableView(NoteCell.reuseID) { NoteCell() }
            cell.title = item.title
            cell.isTask = item.kind == .task
            cell.excerpt = Search.excerpt(of: item.text, terms: terms)
            cell.terms = terms
            cell.toolTip = "Open in \(Self.place(item))"
            cell.needsDisplay = true
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRowView() }
}

final class ElsewhereTableView: NSTableView {
    weak var owner: ElsewhereList?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: owner?.open(row: selectedRow) // return, enter
        default: super.keyDown(with: event)
        }
    }
}

final class ElsewhereHeader: NSView {
    static let reuseID = NSUserInterfaceItemIdentifier("place")
    var text = ""

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let title = NSMutableAttributedString(attributedString: Theme.headerString(text))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        title.draw(with: NSRect(x: 14, y: 9, width: bounds.width - 28, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
