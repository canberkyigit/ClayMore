import AppKit

struct Workspace: Codable, Equatable {
    static let mainID = "main"

    /// "main", or the UUID that names its folder.
    var id: String
    var name: String

    var isMain: Bool { id == Self.mainID }
}

/// The list of workspaces, and which one is open. Each has a folder with its own board, notes, images and archive, so
/// nothing in one can show up in another. The first is the data folder itself, where everything was before there were
/// workspaces; the others are in workspaces/<id>/.
final class Workspaces {
    static let shared = Workspaces()

    private struct Saved: Codable {
        var current: String
        var items: [Workspace]
    }

    private(set) var all: [Workspace]
    private(set) var current: Workspace

    let root: URL
    private let listURL: URL
    /// Replaced by the tests, to keep them out of the user's Trash.
    var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    private init() {
        var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClayMore", isDirectory: true)
        #if DEBUG
        if let custom = ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"] {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        }
        #endif
        self.root = root
        listURL = root.appendingPathComponent("workspaces.json")
        let saved = Self.load(root: root, listURL: listURL)
        all = saved.items
        current = saved.items.first { $0.id == saved.current } ?? saved.items[0]
    }

    /// Always has the main workspace.
    private static func load(root: URL, listURL: URL) -> Saved {
        let fm = FileManager.default
        let main = Workspace(id: Workspace.mainID, name: "Main")
        switch SavedFile.read(listURL) {
        case .missing: break
        case .unreadable: try? fm.moveItem(at: listURL, to: SavedFile.aside(listURL))
        case .data(let data):
            if var saved = try? JSONDecoder().decode(Saved.self, from: data) {
                // An id names a folder, so it has to be one of ours.
                var seen = Set<String>()
                saved.items = saved.items.filter { ($0.isMain || UUID(uuidString: $0.id) != nil) && seen.insert($0.id).inserted }
                if !seen.contains(main.id) { saved.items.insert(main, at: 0) }
                return saved
            }
            try? fm.copyItem(at: listURL, to: SavedFile.aside(listURL))
        }
        // No list, or an unreadable one: any folders there are still hold someone's notes.
        let folders = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("workspaces").path)) ?? []
        let found = folders.filter { UUID(uuidString: $0) != nil }.sorted()
        return Saved(current: main.id, items: [main] + found.enumerated().map { Workspace(id: $1, name: "Workspace \($0 + 2)") })
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(Saved(current: current.id, items: all)).write(to: listURL, options: .atomic)
    }

    func folder(_ id: String) -> URL {
        id == Workspace.mainID ? root : root.appendingPathComponent("workspaces", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    /// The name as it would be saved, or nil if it's blank or another workspace has it.
    func validName(_ name: String, for id: String? = nil) -> String? {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, !all.contains(where: { $0.id != id && Search.fold($0.name) == Search.fold(name) }) else { return nil }
        return name
    }

    /// Adds a workspace without opening it.
    func add(name: String) throws -> Workspace {
        let new = Workspace(id: UUID().uuidString, name: name)
        all.append(new)
        do { try save() } catch {
            all.removeLast()
            throw error
        }
        return new
    }

    func renameCurrent(to name: String) throws {
        guard let i = all.firstIndex(where: { $0.id == current.id }) else { return }
        let old = current
        all[i].name = name
        current = all[i]
        do { try save() } catch {
            all[i] = old
            current = old
            throw error
        }
    }

    /// `Store.open` is what switches; this only remembers it for the next launch.
    func setCurrent(_ workspace: Workspace) {
        current = workspace
        try? save()
    }

    /// Moves a workspace's folder to the Trash. Not the main one, whose folder holds the others, nor the open one.
    func delete(_ workspace: Workspace) throws {
        guard !workspace.isMain, workspace.id != current.id else { return }
        let folder = folder(workspace.id)
        if FileManager.default.fileExists(atPath: folder.path) { try moveToTrash(folder) }
        all.removeAll { $0.id == workspace.id }
        UserDefaults.standard.removeObject(forKey: Store.currentNoteKey(workspace.id))
        try save()
    }
}

// MARK: - Moving notes and tasks

extension Store {
    /// Copies a note into another workspace, images included. False if it isn't safely there, so it must stay here too.
    func copyNote(_ meta: NoteMeta, text: String, to workspace: Workspace) -> Bool {
        guard workspace.id != self.workspace, copyImages(in: text, to: workspace) else { return false }
        let target = Store(workspace: workspace.id)
        var meta = meta
        if meta.file == nil { meta.title = Self.title(from: text) }
        // Only after a move that was cut short can it already be there.
        if FileManager.default.fileExists(atPath: target.noteURL(meta.id).path) { meta.id = UUID() }
        target.addNote(meta, text: text, at: 0)
        target.finishWrites()
        NotificationCenter.default.post(name: Self.otherWorkspaceDidChange, object: nil)
        let check = Store(workspace: workspace.id)
        return check.notes.contains { $0.id == meta.id } && check.noteText(meta.id) == text
    }

    /// The same for a task, which goes to the top of the same column.
    func copyTask(_ task: TaskItem, column: Int, to workspace: Workspace) -> Bool {
        guard workspace.id != self.workspace, copyImages(in: task.detail, to: workspace) else { return false }
        let target = Store(workspace: workspace.id)
        var task = task
        if target.locate(task.id) != nil { task.id = UUID() }
        target.insert(task, column: column, row: 0)
        target.finishWrites()
        NotificationCenter.default.post(name: Self.otherWorkspaceDidChange, object: nil)
        return Store(workspace: workspace.id).locate(task.id) != nil
    }

    /// The originals stay until nothing here uses them (see `removeUnusedImages`).
    private func copyImages(in text: String, to workspace: Workspace) -> Bool {
        let fm = FileManager.default
        let folder = Workspaces.shared.folder(workspace.id).appendingPathComponent("notes/images", isDirectory: true)
        for name in Set(Images.names(in: text)) where fm.fileExists(atPath: imageURL(name).path) {
            let copy = folder.appendingPathComponent(name)
            guard !fm.fileExists(atPath: copy.path) else { continue }
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.copyItem(at: imageURL(name), to: copy)
            } catch { return false }
        }
        return true
    }
}

// MARK: - Interface

/// Shows the open workspace's name in the title bar strip, left of the archive button; click for the menu.
final class WorkspaceButton: NSButton {
    static let maxWidth: CGFloat = 160
    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])))

    var name = "" {
        didSet {
            setAccessibilityLabel("Workspace: \(name)")
            toolTip = "Workspace: \(name)"
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Wide enough for the name, up to a point.
    var fittingWidth: CGFloat {
        min(Self.maxWidth, ceil((name as NSString).size(withAttributes: [.font: Self.font]).width) + 11 + 24)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        Draw.roundedBox(bounds, radius: 8, fill: isHighlighted ? Theme.card : Theme.inputBG, stroke: Theme.cardBorder)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(in: NSRect(x: 11, y: floor((bounds.height - 15) / 2), width: max(0, bounds.width - 11 - 23), height: 15),
                                withAttributes: [.font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        if let chevron = Self.chevron {
            let s = chevron.size
            chevron.draw(in: NSRect(x: bounds.width - 10 - s.width, y: floor((bounds.height - s.height) / 2), width: s.width, height: s.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

enum WorkspaceMenu {
    /// The button's menu, and the one in the menu bar.
    static func fill(_ menu: NSMenu, target: AppDelegate) {
        menu.removeAllItems()
        let current = Workspaces.shared.current
        for (i, workspace) in Workspaces.shared.all.enumerated() {
            let item = menu.addItem(withTitle: workspace.name, action: #selector(AppDelegate.openWorkspace(_:)),
                                    keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.representedObject = workspace.id
            item.state = workspace.id == current.id ? .on : .off
            item.target = target
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "New Workspace…", action: #selector(AppDelegate.newWorkspace(_:)), keyEquivalent: "").target = target
        menu.addItem(withTitle: "Rename “\(current.name)”…", action: #selector(AppDelegate.renameWorkspace(_:)), keyEquivalent: "").target = target
        if !current.isMain {
            menu.addItem(withTitle: "Delete “\(current.name)”…", action: #selector(AppDelegate.deleteWorkspace(_:)), keyEquivalent: "").target = target
        }
    }

    /// "Move to Workspace ▸" for the menus of notes and cards; nil if there's nowhere to move to.
    /// Each item's `representedObject` is a workspace id.
    static func moveItem(target: AnyObject, action: Selector) -> NSMenuItem? {
        let others = Workspaces.shared.all.filter { $0.id != Workspaces.shared.current.id }
        guard !others.isEmpty else { return nil }
        let item = NSMenuItem(title: "Move to Workspace", action: nil, keyEquivalent: "")
        item.submenu = NSMenu()
        for workspace in others {
            let each = item.submenu!.addItem(withTitle: workspace.name, action: action, keyEquivalent: "")
            each.target = target
            each.representedObject = workspace.id
        }
        return item
    }

    /// The workspace a "Move to Workspace" item stands for.
    static func workspace(of item: NSMenuItem) -> Workspace? {
        Workspaces.shared.all.first { $0.id == item.representedObject as? String }
    }

    static func showMoveError(to workspace: Workspace, in window: NSWindow?) {
        Files.showErrors(["It’s still here, and nothing was changed."], title: "Couldn’t move it to “\(workspace.name)”", in: window)
    }
}

/// Asks for a workspace's name. The button stays off while the name is blank or taken.
final class WorkspaceNamePrompt: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    private let id: String?

    /// `workspace` is the one being renamed, or nil for a new one.
    init(renaming workspace: Workspace?) {
        id = workspace?.id
        super.init()
        alert.messageText = workspace.map { "Rename “\($0.name)”" } ?? "New Workspace"
        alert.informativeText = workspace == nil ? "It gets its own board, notes and archive." : ""
        alert.addButton(withTitle: workspace == nil ? "Create" : "Rename")
        alert.addButton(withTitle: "Cancel")
        field.stringValue = workspace?.name ?? ""
        field.placeholderString = "Name"
        field.delegate = self
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        validate()
    }

    private func validate() { alert.buttons[0].isEnabled = Workspaces.shared.validName(field.stringValue, for: id) != nil }

    func controlTextDidChange(_ notification: Notification) { validate() }

    func ask(in window: NSWindow, then: @escaping (String) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in // keeps the prompt alive until it's answered
            guard response == .alertFirstButtonReturn, let name = Workspaces.shared.validName(field.stringValue, for: id) else { return }
            alert.window.orderOut(nil)
            then(name)
        }
    }
}
