import Foundation

enum Priority: Int, Codable, CaseIterable {
    case none, low, medium, high

    var title: String { ["None", "Low", "Medium", "High"][rawValue] }
}

struct TaskItem: Codable {
    var id = UUID()
    var title: String
    var detail: String = ""
    var priority: Priority = .none
    /// nil for tasks from before this was kept.
    var created: Date? = Date()
    /// Last change to the title, description or priority; nil if there hasn't been one.
    var edited: Date?
    /// When it was put in Done; nil in the other columns, and in boards from before this was kept.
    var done: Date?
}

extension TaskItem {
    // Tolerates boards saved before a field existed (synthesized Codable would reject the whole file).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        priority = (try? c.decodeIfPresent(Priority.self, forKey: .priority)) ?? .none
        created = try c.decodeIfPresent(Date.self, forKey: .created)
        edited = try c.decodeIfPresent(Date.self, forKey: .edited)
        done = try c.decodeIfPresent(Date.self, forKey: .done)
    }
}

/// Index entry for a note; the text itself lives in notes/<id>.txt and is read only when opened.
struct NoteMeta: Codable {
    var id = UUID()
    var title = ""
    var modified = Date()
    /// nil for notes from before this was kept.
    var created: Date? = Date()
    var pinned = false
    /// Path of the file the note was opened from; its name is then the note's title.
    var file: String?
}

extension NoteMeta {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? Date()
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        file = try c.decodeIfPresent(String.self, forKey: .file)
        created = try c.decodeIfPresent(Date.self, forKey: .created)
    }
}

struct ArchivedTask: Codable {
    var task: TaskItem
    var archived = Date()
    /// Deleted rather than archived from Done. Missing in archives from before deleted tasks came here.
    var deleted: Bool?
    /// Where it came from, and goes back to; Done if missing.
    var column: Int?
}

/// A deleted note. Its text stays in notes/<id>.txt until it's deleted from the archive too.
struct ArchivedNote: Codable {
    var note: NoteMeta
    var deleted = Date()
}

/// Everything lives in memory; disk writes are debounced and happen off the main thread.
final class Store {
    /// The open workspace's store; `open` replaces it.
    private(set) static var shared = Store(workspace: Workspaces.shared.current.id)
    static let columnTitles = ["Todo", "In Progress", "Done"]

    static let archiveDidChange = Notification.Name("ClayMoreArchiveDidChange")
    static let noteArchiveDidChange = Notification.Name("ClayMoreNoteArchiveDidChange")

    private(set) var columns: [[TaskItem]] = [[], [], []]
    /// Pinned notes first, then the rest; each group most recently modified first.
    private(set) var notes: [NoteMeta] = []

    /// Id of the workspace this holds.
    let workspace: String
    private let dir: URL
    private let boardURL: URL
    private let notesDir: URL
    private let imagesDir: URL
    private let notesIndexURL: URL
    private let archiveURL: URL
    private let archivedNotesURL: URL
    /// Loaded on first use, so the archive never costs launch time.
    private var archiveCache: [ArchivedTask]?
    private var archivedNotesCache: [ArchivedNote]?
    private let io = DispatchQueue(label: "claymore.io", qos: .utility)
    private var pendingBoardSave: DispatchWorkItem?
    /// The index differs from disk only in modification dates; written on the next flush.
    private var notesIndexDirty = false
    /// Folded note text for search; read in the background after launch (see `prepareSearch`), then kept current on save.
    private var searchTexts: [UUID: String]?
    /// Folded text of tasks, with what it was made from.
    private var taskSearchTexts: [UUID: (title: String, detail: String, folded: String)] = [:]

    /// Opens another workspace. Everything unsaved on screen must have been handed to the store before.
    static func open(_ workspace: Workspace) {
        guard workspace.id != shared.workspace else { return }
        shared.finishWrites()
        Workspaces.shared.setCurrent(workspace)
        shared = Store(workspace: workspace.id)
        shared.removeUnusedImages()
        shared.prepareSearch(after: 0.05)
    }

    /// Reads a workspace from disk. Besides `shared`, only for moving things into one that isn't open.
    init(workspace: String) {
        let fm = FileManager.default
        self.workspace = workspace
        dir = Workspaces.shared.folder(workspace)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        boardURL = dir.appendingPathComponent("board.json")
        notesDir = dir.appendingPathComponent("notes", isDirectory: true)
        imagesDir = notesDir.appendingPathComponent("images", isDirectory: true)
        notesIndexURL = dir.appendingPathComponent("notes.json")
        archiveURL = dir.appendingPathComponent("archive.json")
        archivedNotesURL = dir.appendingPathComponent("archived-notes.json")
        try? fm.createDirectory(at: notesDir, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: boardURL) {
            if let saved = try? JSONDecoder().decode([[TaskItem]].self, from: data), saved.count == 3 {
                columns = saved
            } else {
                backUpUnreadable(boardURL)
            }
        }

        if let data = try? Data(contentsOf: notesIndexURL) {
            if let saved = try? JSONDecoder().decode([NoteMeta].self, from: data) {
                notes = saved
            } else {
                // Unreadable index: keep a copy and rebuild it from the note files themselves.
                backUpUnreadable(notesIndexURL)
                rebuildNotesIndex()
            }
        } else {
            // Migrate the single note.txt from v1.
            let legacy = dir.appendingPathComponent("note.txt")
            if let data = try? Data(contentsOf: legacy) {
                let meta = NoteMeta(title: Self.title(from: String(decoding: data, as: UTF8.self)), created: nil)
                try? fm.moveItem(at: legacy, to: noteURL(meta.id))
                notes = [meta]
                writeNotesIndex(sync: true)
            }
        }
    }

    /// Keeps a copy of a file we couldn't parse, instead of overwriting it on the next save.
    private func backUpUnreadable(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        let backup = dir.appendingPathComponent("\(name).unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: url, to: backup)
    }

    private func rebuildNotesIndex() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let archived = Set(archivedNotes.map(\.note.id))
        notes = files.compactMap { url -> NoteMeta? in
            guard url.pathExtension == "txt", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !archived.contains(id) else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            return NoteMeta(id: id, title: Self.title(from: noteText(id)), modified: modified, created: nil)
        }.sorted { $0.modified > $1.modified }
        writeNotesIndex(sync: true)
    }

    private func run(sync: Bool, _ work: @escaping () -> Void) {
        // Serial queue keeps a sync flush from being overwritten by an older async write.
        sync ? io.sync(execute: work) : io.async(execute: work)
    }

    /// Writes whatever is pending and waits until all of it is on disk.
    func finishWrites() {
        flushBoard()
        flushNotesIndex()
        io.sync {}
    }

    // MARK: - Board

    func locate(_ id: UUID) -> (column: Int, row: Int)? {
        for c in 0..<columns.count {
            if let r = columns[c].firstIndex(where: { $0.id == id }) { return (c, r) }
        }
        return nil
    }

    @discardableResult
    func add(_ title: String, to column: Int) -> TaskItem {
        let task = TaskItem(title: title, done: column == 2 ? Date() : nil)
        columns[column].insert(task, at: 0)
        boardChanged()
        return task
    }

    func insert(_ task: TaskItem, column: Int, row: Int) {
        var task = task
        task.done = column == 2 ? Date() : nil
        columns[column].insert(task, at: min(row, columns[column].count))
        boardChanged()
    }

    @discardableResult
    func remove(column: Int, row: Int) -> TaskItem {
        let task = columns[column].remove(at: row)
        boardChanged()
        return task
    }

    /// Moves tasks to the top of Done: those in progress first, then those from Todo.
    func markDone(_ ids: [UUID]) {
        let ids = Set(ids)
        let tasks = [1, 0].flatMap { c in columns[c].filter { ids.contains($0.id) } }
        guard !tasks.isEmpty else { return }
        for c in 0..<2 { columns[c].removeAll { ids.contains($0.id) } }
        let now = Date()
        columns[2].insert(contentsOf: tasks.map { var task = $0; task.done = now; return task }, at: 0)
        boardChanged()
    }

    /// Returns the source column and the final row in the destination column.
    func move(_ id: UUID, to column: Int, row: Int) -> (from: Int, row: Int)? {
        guard let src = locate(id) else { return nil }
        var task = columns[src.column].remove(at: src.row)
        if src.column != column { task.done = column == 2 ? Date() : nil }
        var dst = row
        if src.column == column && src.row < dst { dst -= 1 }
        dst = max(0, min(dst, columns[column].count))
        columns[column].insert(task, at: dst)
        boardChanged()
        return (src.column, dst)
    }

    /// Returns the column that changed, or nil if nothing changed.
    func update(_ id: UUID, title: String, detail: String, priority: Priority) -> Int? {
        guard let (c, r) = locate(id) else { return nil }
        let t = columns[c][r]
        guard t.title != title || t.detail != detail || t.priority != priority else { return nil }
        columns[c][r].title = title
        columns[c][r].detail = detail
        columns[c][r].priority = priority
        columns[c][r].edited = Date()
        boardChanged()
        return c
    }

    private func boardChanged() {
        pendingBoardSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeBoard(sync: false) }
        pendingBoardSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func flushBoard() {
        guard let work = pendingBoardSave else { return }
        work.cancel()
        writeBoard(sync: true)
    }

    private func writeBoard(sync: Bool) {
        pendingBoardSave = nil
        guard let data = try? JSONEncoder().encode(columns) else { return }
        let url = boardURL
        run(sync: sync) { _ = try? data.write(to: url, options: .atomic) }
    }

    // MARK: - Notes

    var currentNoteID: UUID? {
        get { UserDefaults.standard.string(forKey: Self.currentNoteKey(workspace)).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: Self.currentNoteKey(workspace)) }
    }

    static func currentNoteKey(_ workspace: String) -> String {
        workspace == Workspace.mainID ? "CurrentNote" : "CurrentNote-" + workspace
    }

    func noteURL(_ id: UUID) -> URL {
        notesDir.appendingPathComponent(id.uuidString + ".txt")
    }

    func noteText(_ id: UUID) -> String {
        guard let data = try? Data(contentsOf: noteURL(id)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Top of the note's group: index 0 for pinned notes, right after the pinned block otherwise.
    private func topIndex(pinned: Bool) -> Int {
        pinned ? 0 : notes.filter(\.pinned).count
    }

    func createNote() -> NoteMeta {
        let meta = NoteMeta()
        notes.insert(meta, at: topIndex(pinned: false))
        writeNotesIndex(sync: false)
        return meta
    }

    // MARK: - Note images

    func imageURL(_ name: String) -> URL { imagesDir.appendingPathComponent(name) }

    func addImage(_ data: Data, extension ext: String) throws -> String {
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        let name = UUID().uuidString + "." + ext
        try data.write(to: imageURL(name), options: .atomic)
        return name
    }

    /// Deletes image files no note or task refers to any more. Runs only when a workspace opens: after that, undo may
    /// still bring an image back. Queued before any other write, so it sees the notes as they were last saved.
    func removeUnusedImages() {
        let dir = dir, notesDir = notesDir, imagesDir = imagesDir, archiveURL = archiveURL
        let board = columns.joined().map(\.detail)
        io.async {
            let fm = FileManager.default
            guard let images = try? fm.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: [.contentModificationDateKey]),
                  !images.isEmpty, let files = try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil) else { return }
            var used = Set<String>()
            for file in files where file.pathExtension == "txt" {
                guard let data = try? Data(contentsOf: file) else { return } // can't tell what it uses: keep everything
                used.formUnion(Images.names(in: String(decoding: data, as: UTF8.self)))
            }
            used.formUnion(board.flatMap(Images.names))
            // A board or archive that couldn't be read may use any of them: keep everything.
            let backups = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            guard !backups.contains(where: { $0.contains(".unreadable-") }) else { return }
            if fm.fileExists(atPath: archiveURL.path) {
                guard let data = try? Data(contentsOf: archiveURL),
                      let archive = try? JSONDecoder().decode([ArchivedTask].self, from: data) else { return }
                used.formUnion(archive.flatMap { Images.names(in: $0.task.detail) })
            }
            let dayAgo = Date(timeIntervalSinceNow: -86_400)
            for image in images where !used.contains(image.lastPathComponent)
                && UUID(uuidString: image.deletingPathExtension().lastPathComponent) != nil {
                let added = (try? image.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let added, added < dayAgo { try? fm.removeItem(at: image) }
            }
        }
    }

    /// A new note holding a file's text.
    func createNote(text: String, file: String) -> NoteMeta {
        let meta = NoteMeta(title: (file as NSString).lastPathComponent, file: file)
        addNote(meta, text: text, at: 0)
        return meta
    }

    func togglePin(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        var meta = notes.remove(at: i)
        meta.pinned.toggle()
        notes.insert(meta, at: topIndex(pinned: meta.pinned))
        writeNotesIndex(sync: false)
    }

    /// Saves the text and moves the note to the top of its group. Returns true if the list changed.
    @discardableResult
    func saveNote(_ id: UUID, text: String, sync: Bool) -> Bool {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return false }
        var meta = notes.remove(at: i)
        let title = meta.file.map { ($0 as NSString).lastPathComponent } ?? Self.title(from: text)
        let top = topIndex(pinned: meta.pinned)
        let listChanged = i != top || meta.title != title
        meta.title = title
        meta.modified = Date()
        notes.insert(meta, at: top)

        if searchTexts != nil { searchTexts?[id] = Search.fold(Images.strip(text)) }

        let data = Data(text.utf8)
        let url = noteURL(id)
        run(sync: sync) { _ = try? data.write(to: url, options: .atomic) }
        // Typing that doesn't change the title or order only touches the note's own file.
        if listChanged || sync { writeNotesIndex(sync: sync) } else { notesIndexDirty = true }
        return listChanged
    }

    func flushNotesIndex() {
        if notesIndexDirty { writeNotesIndex(sync: true) }
    }

    /// Removes a note for good. Notes with something in them go through `archiveNote` first.
    func deleteNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
        searchTexts?[id] = nil
        let url = noteURL(id)
        io.async { _ = try? FileManager.default.removeItem(at: url) }
        writeNotesIndex(sync: false)
    }

    /// Adds a note that already has text, at `index` within its group.
    func addNote(_ meta: NoteMeta, text: String, at index: Int) {
        insertNote(meta, at: index)
        if searchTexts != nil { searchTexts?[meta.id] = Search.fold(Images.strip(text)) }
        let data = Data(text.utf8)
        let url = noteURL(meta.id)
        // Sync: the note is reopened right away and read back from this file.
        run(sync: true) { _ = try? data.write(to: url, options: .atomic) }
        writeNotesIndex(sync: false)
    }

    private func insertNote(_ meta: NoteMeta, at index: Int) {
        let pinnedCount = topIndex(pinned: false)
        let range = meta.pinned ? 0...pinnedCount : pinnedCount...notes.count
        notes.insert(meta, at: min(max(index, range.lowerBound), range.upperBound))
    }

    private func writeNotesIndex(sync: Bool) {
        notesIndexDirty = false
        guard let data = try? JSONEncoder().encode(notes) else { return }
        let url = notesIndexURL
        run(sync: sync) { _ = try? data.write(to: url, options: .atomic) }
    }

    /// A note's saved text, folded for `Search`.
    func searchText(ofNote id: UUID) -> String {
        if let text = searchTexts?[id] { return text }
        if searchTexts == nil { searchTexts = [:] }
        let text = Search.fold(Images.strip(noteText(id)))
        searchTexts?[id] = text
        return text
    }

    static let searchDidBecomeReady = Notification.Name("ClayMoreSearchDidBecomeReady")
    /// Notes are still being read for the search; `loadedSearchText` doesn't have all of them yet.
    private(set) var isPreparingSearch = false

    /// Reads every note for the search in the background, so that typing in the search box never waits for that.
    func prepareSearch(after delay: Double) {
        isPreparingSearch = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.startPreparingSearch() }
    }

    private func startPreparingSearch() {
        // From here on, saving a note adds its text, and what's read below never replaces that. Saves from before may
        // still be on their way to disk, so the reading starts behind them.
        let known = searchTexts ?? [:]
        searchTexts = known
        let files = notes.map(\.id).filter { known[$0] == nil }.map { ($0, noteURL($0)) }
        io.async { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                let texts = Self.readSearchTexts(files)
                DispatchQueue.main.async { self?.searchPrepared(texts) }
            }
        }
    }

    private func searchPrepared(_ texts: [UUID: String]) {
        let current = Set(notes.map(\.id)) // some may have been deleted meanwhile
        searchTexts?.merge(texts.filter { current.contains($0.key) }) { saved, _ in saved }
        isPreparingSearch = false
        NotificationCenter.default.post(name: Self.searchDidBecomeReady, object: self)
    }

    /// A note's text folded for `Search`, or nil while that's still being read.
    func loadedSearchText(ofNote id: UUID) -> String? {
        isPreparingSearch ? searchTexts?[id] : searchText(ofNote: id)
    }

    /// Folding is most of the work, so it's spread over the cores.
    private static func readSearchTexts(_ files: [(UUID, URL)]) -> [UUID: String] {
        var texts: [UUID: String] = [:]
        let lock = NSLock(), batch = 32
        DispatchQueue.concurrentPerform(iterations: (files.count + batch - 1) / batch) { n in
            autoreleasepool {
                var some: [UUID: String] = [:]
                for (id, url) in files[(n * batch)..<min(files.count, (n + 1) * batch)] {
                    // A huge opened file is read when it's searched, rather than kept in memory just in case.
                    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000,
                          let data = try? Data(contentsOf: url) else { continue }
                    some[id] = Search.fold(Images.strip(String(decoding: data, as: UTF8.self)))
                }
                lock.withLock { texts.merge(some) { $1 } }
            }
        }
        return texts
    }

    /// A task's title and description, folded for `Search`.
    func searchText(of task: TaskItem) -> String {
        if let known = taskSearchTexts[task.id], known.title == task.title, known.detail == task.detail { return known.folded }
        let folded = Search.fold(task.title + "\n" + Images.strip(task.detail))
        taskSearchTexts[task.id] = (task.title, task.detail, folded)
        return folded
    }

    /// A task as a note: its title, an empty line, its description. The opposite of `taskParts`.
    static func noteText(fromTask task: TaskItem) -> String {
        [task.title, task.detail].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Splits a note into a task: its title line and everything after it.
    static func taskParts(fromNote text: String) -> (title: String, detail: String) {
        var lines = text.components(separatedBy: .newlines)
        guard let i = lines.firstIndex(where: { !Images.strip($0).allSatisfy(\.isWhitespace) }) else {
            return (title(from: text), text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let first = lines[i]
        lines[i] = Images.names(in: first).map(Images.reference).joined(separator: "\n")
        if lines[i].isEmpty { lines.remove(at: i) }
        return (title(from: first, limit: .max), lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A task per line of text. An image goes with the line above it.
    static func tasks(fromLines text: String) -> [TaskItem] {
        var tasks: [TaskItem] = []
        for line in text.components(separatedBy: .newlines) {
            let title = title(from: Images.strip(line), limit: .max)
            let images = Images.names(in: line).map(Images.reference).joined(separator: "\n")
            if !title.isEmpty {
                tasks.append(TaskItem(title: title, detail: images))
            } else if !images.isEmpty {
                if tasks.isEmpty { tasks.append(TaskItem(title: "Image")) }
                tasks[tasks.count - 1].detail += (tasks[tasks.count - 1].detail.isEmpty ? "" : "\n") + images
            }
        }
        return tasks
    }

    /// First non-empty line, without leading markdown-ish markers or a checkbox. "Image" if there are only images.
    static func title(from text: String, limit: Int = 80) -> String {
        let strip = CharacterSet(charactersIn: "#*->•").union(.whitespaces)
        var title = ""
        Images.strip(text).enumerateLines { line, stop in
            var t = line.trimmingCharacters(in: strip)
            for box in ["[ ]", "[x]", "[X]"] where t.hasPrefix(box) {
                t = String(t.dropFirst(box.count)).trimmingCharacters(in: .whitespaces)
            }
            if !t.isEmpty {
                title = String(t.prefix(limit))
                stop = true
            }
        }
        return title.isEmpty && !Images.names(in: text).isEmpty ? "Image" : title
    }

    // MARK: - Archive

    /// Newest first.
    var archive: [ArchivedTask] {
        if let cached = archiveCache { return cached }
        var loaded: [ArchivedTask] = []
        if let data = try? Data(contentsOf: archiveURL) {
            if let saved = try? JSONDecoder().decode([ArchivedTask].self, from: data) {
                loaded = saved
            } else {
                backUpUnreadable(archiveURL)
            }
        }
        archiveCache = loaded
        return loaded
    }

    private func setArchive(_ items: [ArchivedTask]) {
        archiveCache = items
        if let data = try? JSONEncoder().encode(items) {
            let url = archiveURL
            run(sync: false) { _ = try? data.write(to: url, options: .atomic) }
        }
        NotificationCenter.default.post(name: Self.archiveDidChange, object: nil)
    }

    func archiveTask(column: Int, row: Int) {
        let task = remove(column: column, row: row)
        setArchive([ArchivedTask(task: task)] + archive)
    }

    /// Moves every task in Done to the archive. Returns how many were archived.
    @discardableResult
    func archiveDone() -> Int {
        let done = columns[2]
        guard !done.isEmpty else { return 0 }
        columns[2] = []
        boardChanged()
        let now = Date()
        setArchive(done.map { ArchivedTask(task: $0, archived: now) } + archive)
        return done.count
    }

    /// Tasks stay in Done this long.
    static let doneDays = 7
    static var archivesOldDone: Bool {
        get { !UserDefaults.standard.bool(forKey: "KeepDoneTasks") }
        set { UserDefaults.standard.set(!newValue, forKey: "KeepDoneTasks") }
    }

    /// Moves tasks that have been in Done for a week to the archive. Returns how many.
    @discardableResult
    func archiveOldDone(now: Date = Date()) -> Int {
        // From before the date was kept: their week starts now.
        let undated = columns[2].indices.filter { columns[2][$0].done == nil }
        for i in undated { columns[2][i].done = now }
        if !undated.isEmpty { boardChanged() }
        guard Self.archivesOldDone else { return 0 }
        let limit = now.addingTimeInterval(-Double(Self.doneDays) * 86_400)
        let old = columns[2].filter { $0.done.map { $0 <= limit } == true }
        guard !old.isEmpty else { return 0 }
        columns[2].removeAll { $0.done.map { $0 <= limit } == true }
        boardChanged()
        setArchive(old.map { ArchivedTask(task: $0, archived: now) } + archive)
        return old.count
    }

    /// Moves a deleted task to the archive.
    func deleteTask(column: Int, row: Int) {
        let task = remove(column: column, row: row)
        setArchive([ArchivedTask(task: task, deleted: true, column: column)] + archive)
    }

    /// Puts an archived task back in the column it came from.
    func restoreArchived(at index: Int, row: Int = 0) {
        var items = archive
        let item = items.remove(at: index)
        insert(item.task, column: columns.indices.contains(item.column ?? 2) ? item.column ?? 2 : 2, row: row)
        setArchive(items)
    }

    func deleteArchived(at index: Int) {
        var items = archive
        items.remove(at: index)
        setArchive(items)
    }

    func deleteAllArchivedTasks() { setArchive([]) }

    // MARK: - Archived notes

    /// Most recently deleted first.
    var archivedNotes: [ArchivedNote] {
        if let cached = archivedNotesCache { return cached }
        var loaded: [ArchivedNote] = []
        if let data = try? Data(contentsOf: archivedNotesURL) {
            if let saved = try? JSONDecoder().decode([ArchivedNote].self, from: data) {
                loaded = saved
            } else {
                backUpUnreadable(archivedNotesURL)
            }
        }
        archivedNotesCache = loaded
        return loaded
    }

    private func setArchivedNotes(_ items: [ArchivedNote]) {
        archivedNotesCache = items
        if let data = try? JSONEncoder().encode(items) {
            let url = archivedNotesURL
            run(sync: false) { _ = try? data.write(to: url, options: .atomic) }
        }
    }

    /// Moves a deleted note to the archive, with its latest text.
    func archiveNote(_ id: UUID, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        var meta = notes.remove(at: i)
        if meta.file == nil { meta.title = Self.title(from: text) }
        if searchTexts != nil { searchTexts?[id] = Search.fold(Images.strip(text)) }
        let data = Data(text.utf8)
        let url = noteURL(id)
        run(sync: true) { _ = try? data.write(to: url, options: .atomic) }
        // Into one list before out of the other: a crash in between can't lose the note.
        setArchivedNotes([ArchivedNote(note: meta)] + archivedNotes)
        writeNotesIndex(sync: false)
        NotificationCenter.default.post(name: Self.noteArchiveDidChange, object: nil)
    }

    /// Puts an archived note back, at `index` within its group. False if it's no longer in the archive.
    @discardableResult
    func restoreArchivedNote(_ id: UUID, at index: Int) -> Bool {
        var items = archivedNotes
        guard let i = items.firstIndex(where: { $0.note.id == id }) else { return false }
        insertNote(items.remove(at: i).note, at: index)
        writeNotesIndex(sync: false)
        setArchivedNotes(items)
        NotificationCenter.default.post(name: Self.noteArchiveDidChange, object: nil)
        return true
    }

    /// Deletes archived notes for good. Their images go at a later launch, unless other notes use them.
    func deleteArchivedNotes(_ ids: [UUID]) {
        let ids = Set(ids).intersection(archivedNotes.map(\.note.id)) // never a note that's been restored meanwhile
        setArchivedNotes(archivedNotes.filter { !ids.contains($0.note.id) })
        for id in ids {
            searchTexts?[id] = nil
            let url = noteURL(id)
            io.async { _ = try? FileManager.default.removeItem(at: url) }
        }
        NotificationCenter.default.post(name: Self.noteArchiveDidChange, object: nil)
    }
}
