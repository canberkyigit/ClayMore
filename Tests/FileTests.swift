import AppKit

/// Just enough of a drag for the drop handlers: a pasteboard.
final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("ClayMoreTests-\(ProcessInfo.processInfo.processIdentifier)")) // suites run side by side
    let draggingLocation: NSPoint
    init(_ urls: [URL], at location: NSPoint = .zero) {
        draggingLocation = location
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(urls as [NSURL])
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// Opening files of any kind by dropping them, and saving a note with ⌘S.
func fileTests() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClayMoreFiles-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func file(_ name: String, _ data: Data) -> URL {
        let url = dir.appendingPathComponent(name)
        try! data.write(to: url)
        return url
    }

    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let root = window.contentView as! RootView
    let split = root.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let tv = notes.textView
    let store = Store.shared
    pump()

    let config = file("settings.zzz", Data("{\n  \"şehir\": \"İzmir\"\n}\n".utf8))
    check("the editor accepts a dropped file", tv.draggingEntered(FakeDrag([config])) == .copy)
    check("the editor opens it", tv.performDragOperation(FakeDrag([config])))
    pump()
    check("an unknown extension opens as text", tv.string == "{\n  \"şehir\": \"İzmir\"\n}\n", tv.string)
    check("the note is named after the file", store.notes.contains { $0.title == "settings.zzz" }, store.notes.map(\.title))
    check("the cursor is at the top", tv.selectedRange().location == 0)

    tv.insertText("// edit\n", replacementRange: NSRange(location: 0, length: 0))
    pump(autosave)
    check("editing keeps the file's name", store.notes.contains { $0.title == "settings.zzz" }, store.notes.map(\.title))
    check("the original file is untouched", (try? String(contentsOf: config, encoding: .utf8))?.hasPrefix("{") == true)
    delegate.setSearch("settings.zzz")
    check("search finds a file by name", notes.hasMatch)
    delegate.setSearch("")

    let plain = file("Makefile", Data("all:\n\techo hi\n".utf8))
    let turkish = file("eski.txt", "ığüşöç İstanbul".data(using: .windowsCP1254)!)
    let count = store.notes.count
    check("the rest of the window accepts files", root.draggingEntered(FakeDrag([plain, turkish])) == .copy
          && root.performDragOperation(FakeDrag([plain, turkish])))
    pump()
    check("every dropped file becomes a note", store.notes.count == count + 2, store.notes.map(\.title))
    check("old Turkish encoding is read", tv.string == "ığüşöç İstanbul", tv.string)

    let binary = file("data.bin", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x1A]))
    split.setPosition(split.bounds.width, ofDividerAt: 0)
    check("notes can be hidden", split.notesHidden && !split.boardHidden)
    _ = root.performDragOperation(FakeDrag([binary]))
    pump()
    check("a binary file opens as hex", tv.string == "8950 4e47 001a", tv.string)
    check("opening a file shows the hidden notes", !split.notesHidden)
    check("⌘S on a hex dump can't suggest the original's name",
          store.notes.contains { $0.title == "data.bin.hex" }, store.notes.map(\.title))
    check("UTF-16 is read", Files.decode("merhaba".data(using: .utf16)!) == "merhaba")
    check("a folder is refused", (try? Files.read(dir)) == nil)

    // ⌘S
    check("suggested names", Files.suggestedName(for: NoteMeta(title: "a/b: c")) == "a-b- c.txt"
          && Files.suggestedName(for: NoteMeta()) == "Untitled.txt"
          && Files.suggestedName(for: NoteMeta(title: "x", file: "/tmp/run.sh")) == "run.sh")
    let saved = dir.appendingPathComponent("out.md")
    try? Files.write("çıktı", to: saved)
    check("saving writes the text", (try? String(contentsOf: saved, encoding: .utf8)) == "çıktı")
    let saveItem = NSApp.mainMenu!.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "s" }
    check("⌘S is in the menu and enabled", saveItem.map { delegate.validateMenuItem($0) } == true)
    delegate.saveToFile(nil)
    pump(1)
    check("⌘S opens the save panel", window.attachedSheet is NSSavePanel, window.attachedSheet as Any)
    if let panel = window.attachedSheet { window.endSheet(panel, returnCode: .cancel) }
}
