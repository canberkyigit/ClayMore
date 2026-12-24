import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSTextFieldDelegate, NSMenuDelegate {
    private var window: NSWindow!
    private var board: BoardView!
    private var notes: NotesView!
    private var split: MainSplitView!
    /// Files that launched the app; they arrive before the window exists.
    private var filesToOpen: [URL] = []
    private let searchBox = SearchBox()
    private var launchedAtLogin = false
    private var windowWasClosed = false
    private let archiveButton = ArchiveButton()
    private let workspaceButton = WorkspaceButton()
    private let elsewhere = Elsewhere()
    private var archiveBuilt = false
    private let saveWarning = SaveWarning(frame: NSRect(origin: .zero, size: SaveWarning.size))
    private var retryTimer: Timer?
    /// Asked before quitting with something unsaved. Replaced by the tests.
    var quitsUnsaved: (Error) -> Bool = AppDelegate.askToQuitUnsaved
    /// Built when first opened.
    private lazy var archiveView: ArchiveView = {
        let view = ArchiveView(frame: split.frame)
        archiveBuilt = true
        view.autoresizingMask = [.width, .height]
        view.onClose = { [weak self] in self?.closeArchive() }
        view.onNoteRestored = { [weak self] in self?.notes.reloadList() }
        return view
    }()
    private var archiveOpen: Bool { archiveButton.isOpen }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Login items are launched with keyAEPropData = keyAELaunchedAsLogInItem ('prdt' = 'lgit').
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.paramDescriptor(forKeyword: 0x7072_6474)?.enumCodeValue == 0x6C67_6974
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DebugHooks.beforeLaunch()
        #endif
        NSApp.mainMenu = MainMenu.build()

        let size = NSSize(width: 1280, height: 780)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "ClayMore"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.backgroundColor = Theme.windowBG
        window.minSize = NSSize(width: 920, height: 460)

        let boardWidth = floor(size.width * 0.55)
        board = BoardView(frame: NSRect(x: 0, y: 0, width: boardWidth, height: size.height))
        notes = NotesView(frame: NSRect(x: boardWidth + 1, y: 0, width: size.width - boardWidth - 1, height: size.height))
        split = MainSplitView(frame: NSRect(origin: .zero, size: size), board: board, notes: notes)
        split.onPanesChanged = { [weak self] in self?.panesChanged() }
        // Selected note text → task at the top of Todo; focus stays in the note.
        notes.onCreateTask = { [weak self] text in self?.board.createTask(fromNote: text, column: 0, row: 0, focus: false) }
        // Selected lines → a task each, and the board comes in to show them.
        notes.onCreateTasks = { [weak self] tasks in
            self?.board.createTasks(tasks)
            self?.split.showBoard()
        }
        notes.onBoardChanged = { [weak self] column in self?.board.columns[column].reload() }
        // Anything new is shown, even if it wouldn't match the current search.
        notes.onNewNote = { [weak self] in self?.setSearch("") }
        board.onAdd = { [weak self] in self?.setSearch("") }
        // Root view: the split fills it, the search field floats in the title bar strip above it.
        let root = RootView(frame: split.frame)
        root.onDropFiles = { [weak self] in self?.openFiles($0, at: $1) }
        notes.textView.onDropFiles = root.onDropFiles
        board.onDropFiles = { [weak self] in self?.openFiles($0) }
        split.autoresizingMask = [.width, .height]
        root.addSubview(split)
        window.contentView = root
        setUpSearch(in: root)
        setUpSaveWarning(in: root)

        if !window.setFrameUsingName("ClayMoreMain") { window.center() }
        window.setFrameAutosaveName("ClayMoreMain")
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            self?.windowWasClosed = true
        }

        if !split.notesHidden { window.makeFirstResponder(notes.textView) }
        #if DEBUG
        if DebugHooks.simulateLoginLaunch { launchedAtLogin = true }
        #endif
        if launchedAtLogin {
            // Started with the Mac: stay out of the way, ready for ⌃⌥C / Dock click.
            NSApp.hide(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        NotificationCenter.default.addObserver(forName: Store.searchDidBecomeReady, object: nil, queue: nil) { [weak self] note in
            if Search.isActive, note.object as? Store === Store.shared { self?.notes.applySearch() }
        }
        Store.shared.removeUnusedImages()
        Store.shared.prepareSearch(after: 0.3)
        DispatchQueue.main.async { [weak self] in self?.archiveOldDone() }
        if !filesToOpen.isEmpty { openFiles(filesToOpen) }
        showUnreadable()
        HotKey.register { [weak self] in self?.toggleWindow() }

        #if DEBUG
        DebugHooks.afterLaunch(window: window)
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindowReadyToType()
        return false
    }

    // The app stays open for days, so launch alone isn't enough.
    func applicationDidBecomeActive(_ notification: Notification) {
        archiveOldDone()
        notes?.readAgain()
    }

    private func archiveOldDone() {
        // Not under an open editor, which may be on one of them.
        if board?.isEditing == false { Store.shared.archiveOldDone() }
    }

    func applicationDidResignActive(_ notification: Notification) { flush() }
    func applicationWillTerminate(_ notification: Notification) { flush() }

    private func flush() {
        notes.flush()
        Store.shared.flushNotesIndex()
        Store.shared.flushBoard()
    }

    // MARK: - When the disk won't cooperate

    private func setUpSaveWarning(in root: NSView) {
        let size = SaveWarning.size
        saveWarning.frame.origin = NSPoint(x: floor((root.bounds.width - size.width) / 2), y: 24)
        saveWarning.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        saveWarning.onRetry = { Store.shared.saver.retry(sync: false) }
        root.addSubview(saveWarning)
        NotificationCenter.default.addObserver(forName: Saver.didChange, object: nil, queue: nil) { [weak self] _ in self?.savingChanged() }
    }

    private func savingChanged() {
        let error = Store.shared.saver.error
        saveWarning.show(error)
        if error == nil {
            retryTimer?.invalidate()
            retryTimer = nil
        } else if retryTimer == nil {
            retryTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in Store.shared.saver.retry(sync: false) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard window != nil else { return .terminateNow }
        board.closeEditor()
        flush()
        guard !Store.shared.finishWrites(), let error = Store.shared.saver.error else { return .terminateNow }
        return quitsUnsaved(error) ? .terminateNow : .terminateCancel
    }

    private static func askToQuitUnsaved(_ error: Error) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Your latest changes aren’t saved"
        alert.informativeText = "They couldn’t be written: \(Saver.reason(error)). If you quit now, they’re lost."
        alert.addButton(withTitle: "Don’t Quit")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Says so if some of the workspace's data couldn't be read, instead of just showing less.
    private func showUnreadable() {
        let what = Store.shared.unreadable
        guard !what.isEmpty, window.attachedSheet == nil else { return }
        Store.shared.clearUnreadable()
        Files.showErrors(what, title: "Some of your data couldn’t be read", in: window)
    }

    // MARK: - Window

    private func toggleWindow() {
        if NSApp.isActive && window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            showWindowReadyToType()
        }
    }

    /// Every (re)open lands with the cursor in the note editor, so you can type immediately.
    /// After the window was closed, that's a blank note; the previous one stays in the list.
    private func showWindowReadyToType() {
        let reopening = windowWasClosed
        showWindow()
        if reopening { closeArchive() }
        guard !archiveOpen else { return }
        guard !split.notesHidden else { return } // board only: keep it that way
        if reopening { notes.newNote() } else { notes.focusEditor() }
    }

    private func showWindow() {
        windowWasClosed = false
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Keeps the keyboard out of a side that was just hidden.
    private func panesChanged() {
        if split.notesHidden {
            window?.makeFirstResponder(nil)
        } else if split.boardHidden {
            notes.focusEditor()
        }
    }

    // MARK: - Files

    /// Dropped on the Dock icon, or Open With in Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard window != nil else { filesToOpen += urls; return }
        openFiles(urls)
    }

    /// Opens each file as a note, and adds images to the open note at `index` or the cursor.
    /// The files themselves are left alone.
    private func openFiles(_ urls: [URL], at index: Int? = nil) {
        filesToOpen = []
        showWindow()
        closeArchive()
        var (images, errors) = Images.addAll(urls.filter(Images.isImage))
        if !images.isEmpty {
            split.showNotes()
            notes.insertImages(images, at: index)
        }
        for url in urls where !Images.isImage(url) {
            do {
                let file = try Files.read(url)
                split.showNotes()
                notes.openFile(text: file.text, path: file.path)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        Files.showErrors(errors, in: window)
    }

    @objc func saveToFile(_ sender: Any?) { notes.saveToFile() }

    @objc func insertImage(_ sender: Any?) {
        closeArchive()
        split.showNotes()
        notes.chooseImages()
    }

    // MARK: - Search (centered in the title bar; filters notes and cards as you type)

    /// A plain field rather than an NSToolbar, which cost ~50 ms of launch time.
    private func setUpSearch(in root: NSView) {
        elsewhere.onResults = { [weak self] in self?.notes.showElsewhere($0, terms: $1) }
        notes.elsewhere.onOpen = { [weak self] in self?.openFound($0) }
        for name in [Store.archiveDidChange, Store.noteArchiveDidChange, Store.otherWorkspaceDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.elsewhere.invalidate()
                if Search.isActive { self?.elsewhere.search(Search.terms) }
            }
        }
        searchBox.field.delegate = self
        searchBox.onClear = { [weak self] in
            self?.setSearch("")
            self?.focusSearch(nil)
        }
        // Centered in the strip above the panels, with equal space above and below.
        let height: CGFloat = 26, width: CGFloat = 320
        let midY = root.bounds.height - Theme.topInset / 2
        searchBox.frame = NSRect(x: floor((root.bounds.width - width) / 2), y: floor(midY - height / 2), width: width, height: height)
        searchBox.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        root.addSubview(searchBox)

        archiveButton.target = self
        archiveButton.action = #selector(toggleArchive(_:))
        archiveButton.frame = NSRect(x: root.bounds.width - 12 - 34, y: searchBox.frame.minY, width: 34, height: height)
        archiveButton.autoresizingMask = [.minXMargin, .minYMargin]
        root.addSubview(archiveButton)

        workspaceButton.target = self
        workspaceButton.action = #selector(showWorkspaceMenu(_:))
        workspaceButton.autoresizingMask = [.minXMargin, .minYMargin]
        root.addSubview(workspaceButton)
        updateWorkspaceButton()
    }

    private func updateWorkspaceButton() {
        workspaceButton.name = Workspaces.shared.current.name
        let width = workspaceButton.fittingWidth, archive = archiveButton.frame
        workspaceButton.frame = NSRect(x: archive.minX - 8 - width, y: archive.minY, width: width, height: archive.height)
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === searchBox.field { setSearch(searchBox.field.stringValue) }
    }

    func setSearch(_ query: String) {
        if searchBox.field.stringValue != query { searchBox.field.stringValue = query }
        searchBox.textChanged()
        let wasActive = Search.isActive
        Search.set(query)
        guard wasActive || Search.isActive else { return }
        board.applySearch()
        notes.applySearch()
        if archiveOpen { archiveView.applySearch() }
        elsewhere.search(Search.terms)
    }

    /// Goes to something the search found in another workspace or an archive.
    private func openFound(_ item: FoundItem) {
        let terms = Search.terms
        if item.workspace.id != Workspaces.shared.current.id {
            switchWorkspace(to: item.workspace)
            guard item.workspace.id == Workspaces.shared.current.id else { return } // it said why
        }
        if item.archived {
            openArchive()
            archiveView.show(item.kind == .note ? .notes : .tasks, selecting: item.id)
        } else if item.kind == .note {
            split.showNotes()
            notes.reveal(item.id, terms: terms)
        } else {
            split.showBoard()
            board.reveal(item.id)
        }
    }

    @objc func focusSearch(_ sender: Any?) {
        showWindow()
        window.makeFirstResponder(searchBox.field)
    }

    // ↩ opens the first matching note (or selects the first card), ↓ goes to the results list, esc clears.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            if archiveOpen { window.makeFirstResponder(archiveView.list); return true }
            guard Search.isActive else { return false }
            if Store.shared.isPreparingSearch { notes.applySearch(complete: true) }
            // A visible side comes first; a hidden one opens only if that's where the match is.
            if split.notesHidden && board.focusFirstMatch() { return true }
            if notes.hasMatch {
                split.showNotes()
                _ = notes.openFirstMatch(focusList: sel == #selector(NSResponder.moveDown(_:)))
            } else if board.hasMatch {
                split.showBoard()
                _ = board.focusFirstMatch()
            } else if !notes.elsewhere.isHidden {
                split.showNotes()
                _ = notes.elsewhere.focusFirst()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            setSearch("")
            if archiveOpen { window.makeFirstResponder(archiveView.list); return true }
            if split.notesHidden { window.makeFirstResponder(nil) } else { notes.focusEditor() }
            return true
        default:
            return false
        }
    }

    // MARK: - Launch at login (user-toggled from the ClayMore menu)

    @objc func toggleLaunchAtLogin(_ sender: Any?) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleLaunchAtLogin(_:)):
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
        case #selector(toggleArchivesOldDone(_:)):
            item.state = Store.archivesOldDone ? .on : .off
        case #selector(createTaskFromSelection(_:)):
            return notes.canCreateTaskFromSelection
        case #selector(archiveDoneTasks(_:)):
            return !Store.shared.columns[2].isEmpty
        case #selector(saveToFile(_:)):
            return !archiveOpen && !split.notesHidden && notes.canSaveToFile
        case #selector(openWorkspace(_:)), #selector(newWorkspace(_:)), #selector(renameWorkspace(_:)), #selector(deleteWorkspace(_:)):
            return canSwitchWorkspace
        default:
            break
        }
        return true
    }

    // MARK: - Workspaces

    func menuNeedsUpdate(_ menu: NSMenu) { WorkspaceMenu.fill(menu, target: self) }

    @objc private func showWorkspaceMenu(_ sender: NSButton) {
        let menu = NSMenu()
        WorkspaceMenu.fill(menu, target: self)
        // Its right edge lines up with the button's.
        menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.maxX - menu.size.width, y: sender.bounds.maxY + 6), in: sender)
    }

    /// Not while a sheet is open: what it's about to do belongs to the workspace it was opened in.
    private var canSwitchWorkspace: Bool { window.attachedSheet == nil }

    @objc func openWorkspace(_ sender: NSMenuItem) {
        if let workspace = WorkspaceMenu.workspace(of: sender) { switchWorkspace(to: workspace) }
    }

    func switchWorkspace(to workspace: Workspace) {
        guard canSwitchWorkspace, workspace.id != Workspaces.shared.current.id else { return }
        showWindow()
        // Everything on screen goes to the workspace it belongs to first.
        board.closeEditor()
        flush()
        guard Store.shared.finishWrites() else {
            // They're only in memory, which goes with the switch.
            Files.showErrors(["This workspace has changes that couldn’t be saved yet."], title: "Couldn’t switch to “\(workspace.name)”", in: window)
            return
        }
        if archiveOpen {
            // At once, not faded: its rows belong to the workspace being left.
            archiveButton.isOpen = false
            split.isHidden = false
            archiveView.removeFromSuperview()
        }
        setSearch("")
        notes.textView.breakUndoCoalescing()

        let old = Workspaces.shared.current.id
        Store.open(workspace)
        board.loadStore(leaving: old)
        notes.loadStore()
        archiveOldDone()
        if archiveBuilt { archiveView.show(.notes) }
        // Undoing something from the other workspace would put it in this one.
        window.undoManager?.removeAllActions()
        updateWorkspaceButton()
        if split.notesHidden { window.makeFirstResponder(nil) } else { notes.focusEditor() }
        showUnreadable()
    }

    @objc func newWorkspace(_ sender: Any?) {
        askName(renaming: nil) { [weak self] name in
            self?.switchWorkspace(to: try Workspaces.shared.add(name: name))
        }
    }

    @objc func renameWorkspace(_ sender: Any?) {
        askName(renaming: Workspaces.shared.current) { [weak self] name in
            try Workspaces.shared.renameCurrent(to: name)
            self?.updateWorkspaceButton()
        }
    }

    private func askName(renaming workspace: Workspace?, then: @escaping (String) throws -> Void) {
        guard canSwitchWorkspace else { return }
        showWindow()
        WorkspaceNamePrompt(renaming: workspace).ask(in: window) { [weak self] name in
            // Once the sheet is gone, as nothing switches under one.
            DispatchQueue.main.async {
                do { try then(name) } catch { Files.showErrors([error.localizedDescription], title: "Couldn’t save the workspace", in: self?.window) }
            }
        }
    }

    @objc func deleteWorkspace(_ sender: Any?) {
        let workspace = Workspaces.shared.current
        guard canSwitchWorkspace, !workspace.isMain else { return }
        showWindow()
        flush()
        let tasks = Store.shared.columns.joined().count, notes = Store.shared.notes.filter { !$0.title.isEmpty }.count
        let alert = NSAlert()
        alert.messageText = "Delete “\(workspace.name)”?"
        alert.informativeText = "Its \(notes) note\(notes == 1 ? "" : "s"), \(tasks) task\(tasks == 1 ? "" : "s") and archive move to the Trash."
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                if let main = Workspaces.shared.all.first(where: \.isMain) { self.switchWorkspace(to: main) }
                do { try Workspaces.shared.delete(workspace) } catch {
                    Files.showErrors([error.localizedDescription], title: "Couldn’t delete “\(workspace.name)”", in: self.window)
                }
            }
        }
    }

    // MARK: - Archive & selection → task

    @objc func toggleArchive(_ sender: Any?) {
        if archiveOpen && window.isVisible { closeArchive() } else { openArchive() }
    }

    private func openArchive() {
        showWindow()
        guard !archiveOpen else { return }
        flush() // so it shows notes as they are now
        archiveButton.isOpen = true
        archiveView.frame = split.frame
        window.contentView?.addSubview(archiveView, positioned: .above, relativeTo: split)
        archiveView.show(.notes)
        window.makeFirstResponder(archiveView.list)
        showUnreadable()
        fadeArchive(to: 1) { [weak self] in
            // Out of the way entirely, or its cursors and tooltips would show through.
            if self?.archiveOpen == true { self?.split.isHidden = true }
        }
    }

    private func closeArchive(focusNote: Bool = true) {
        guard archiveOpen else { return }
        archiveButton.isOpen = false
        split.isHidden = false
        if focusNote && !split.notesHidden { notes.focusEditor() } else { window.makeFirstResponder(nil) }
        fadeArchive(to: 0) { [weak self] in
            if self?.archiveOpen == false { self?.archiveView.removeFromSuperview() }
        }
    }

    private func fadeArchive(to alpha: CGFloat, then: @escaping () -> Void) {
        if alpha == 1 { archiveView.alphaValue = 0 }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            archiveView.animator().alphaValue = alpha
        }, completionHandler: then)
    }

    @objc func archiveDoneTasks(_ sender: Any?) { board.archiveDone() }

    @objc func toggleArchivesOldDone(_ sender: Any?) {
        Store.archivesOldDone.toggle()
        archiveOldDone()
    }

    @objc func createTaskFromSelection(_ sender: Any?) { notes.createTaskFromSelection() }

    // MARK: - Menu actions

    @objc func newTask(_ sender: Any?) {
        showWindow()
        closeArchive()
        split.showBoard()
        board.columns[0].focusAddField()
    }

    @objc func newNote(_ sender: Any?) {
        showWindow()
        closeArchive()
        split.showNotes()
        notes.newNote()
    }

    @objc func focusBoard(_ sender: Any?) {
        closeArchive()
        split.showBoard()
        board.focus(column: 0)
    }

    @objc func focusNotes(_ sender: Any?) {
        closeArchive()
        split.showNotes()
        notes.focusEditor()
    }

    @objc func biggerFont(_ sender: Any?) { notes.adjustFontSize(by: 1) }
    @objc func smallerFont(_ sender: Any?) { notes.adjustFontSize(by: -1) }
    @objc func resetFont(_ sender: Any?) { notes.adjustFontSize(by: 0) }
}
