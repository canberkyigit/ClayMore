import AppKit

/// Images in notes: pasting, dropping, saving as text, undo, and cleaning up unused files.
func imageTests() {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("ClayMoreImages-\(UUID().uuidString)")
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    func png(_ width: Int, _ height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }
    let photo = dir.appendingPathComponent("photo.png")
    try! png(3000, 1500).write(to: photo)

    // Files left in notes/images before launch: one old and unused, one new, one that isn't ours.
    let dataDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAYMORE_DATA_DIR"]!)
    let imagesDir = dataDir.appendingPathComponent("notes/images")
    try! fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
    let old = imagesDir.appendingPathComponent(UUID().uuidString + ".png"), used = imagesDir.appendingPathComponent(UUID().uuidString + ".png")
    let recent = imagesDir.appendingPathComponent(UUID().uuidString + ".png"), foreign = imagesDir.appendingPathComponent("mine.png")
    let onCard = imagesDir.appendingPathComponent(UUID().uuidString + ".png"), onArchived = imagesDir.appendingPathComponent(UUID().uuidString + ".png")
    let card = TaskItem(title: "Card", detail: Images.reference(onCard.lastPathComponent))
    let archived = ArchivedTask(task: TaskItem(title: "Old", detail: Images.reference(onArchived.lastPathComponent)))
    try! JSONEncoder().encode([[card], [], []]).write(to: dataDir.appendingPathComponent("board.json"))
    try! JSONEncoder().encode([archived]).write(to: dataDir.appendingPathComponent("archive.json"))
    for url in [old, used, recent, foreign, onCard, onArchived] { try! png(4, 4).write(to: url) }
    for url in [old, used, foreign, onCard, onArchived] {
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200_000)], ofItemAtPath: url.path)
    }
    try! Data("![](images/\(used.lastPathComponent))".utf8).write(to: dataDir.appendingPathComponent("notes/\(UUID().uuidString).txt"))

    let delegate = AppDelegate()
    NSApp.delegate = delegate
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let window = NSApp.windows.first { $0.title == "ClayMore" }!
    let split = window.contentView!.subviews.compactMap { $0 as? MainSplitView }.first!
    let notes = split.subviews.compactMap { $0 as? NotesView }.first!
    let tv = notes.textView
    let store = Store.shared
    func attachments() -> [NoteImage] {
        var out: [NoteImage] = []
        tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length)) { v, _, _ in
            if let image = v as? NoteImage { out.append(image) }
        }
        return out
    }
    func disk() -> String { store.noteText(store.currentNoteID!) }
    pump(0.4)
    check("launch removes only old unused images", !fm.fileExists(atPath: old.path)
          && [used, recent, foreign].allSatisfy { fm.fileExists(atPath: $0.path) })

    // ⌘V with a copied screenshot, cursor in the middle of the first line.
    let pb = NSPasteboard(name: .init("ClayMoreImageTests"))
    pb.clearContents()
    pb.setData(png(200, 100), forType: .png)
    tv.insertText("Trip\nsecond line", replacementRange: NSRange(location: 0, length: 0))
    pump(0.1)
    tv.setSelectedRange(NSRange(location: 2, length: 0))
    check("a copied screenshot pastes", tv.pasteImages(from: pb))
    check("it goes below the cursor's line", tv.string == "Trip\n\u{FFFC}\nsecond line", tv.string.debugDescription)
    check("the cursor lands after it", tv.selectedRange() == NSRange(location: 7, length: 0), tv.selectedRange())
    pump(autosave)
    let first = attachments().first?.name ?? "?"
    check("the note is saved as plain text", disk() == "Trip\n![](images/\(first))\nsecond line", disk())
    check("the image file is saved", fm.fileExists(atPath: store.imageURL(first).path))
    pb.setString("cells", forType: .string)
    check("text wins when both are copied", !tv.pasteImages(from: pb))

    // Dropping a file on the last line.
    let end = NSRange(location: (tv.string as NSString).length - 1, length: 1)
    let glyphs = tv.firstRect(forCharacterRange: end, actualRange: nil)
    let drag = FakeDrag([photo], at: window.convertPoint(fromScreen: NSPoint(x: glyphs.midX, y: glyphs.midY)))
    check("the editor accepts an image file", tv.draggingEntered(drag) == .copy && tv.performDragOperation(drag))
    check("a dropped image goes below that line", tv.string == "Trip\n\u{FFFC}\nsecond line\n\u{FFFC}\n", tv.string.debugDescription)
    check("screenshot thumbnails and browser images are accepted",
          Set(Files.dragTypes).isSubset(of: Set(tv.registeredDraggedTypes)))
    if let big = attachments().last {
        let size = big.attachmentBounds(for: [:], location: tv.textLayoutManager!.documentRange.location,
                                        textContainer: tv.textContainer, proposedLineFragment: .zero, position: .zero).size
        check("a large image is scaled to fit", size.width <= tv.textContainer!.size.width && size.height <= 420
              && abs(size.width / size.height - 2) < 0.05, size)
    }
    pump(autosave)

    // Undo, and typing after an image.
    let before = tv.string
    tv.insertText("", replacementRange: NSRange(location: 5, length: 1))
    pump(0.1)
    check("an image can be deleted", attachments().count == 1)
    tv.undoManager!.undo()
    check("⌘Z brings it back", tv.string == before && attachments().first?.name == first)
    tv.setSelectedRange(NSRange(location: tv.textStorage!.length, length: 0))
    tv.insertText("x", replacementRange: tv.selectedRange())
    let spacing = (tv.textStorage!.attribute(.paragraphStyle, at: tv.textStorage!.length - 1, effectiveRange: nil) as? NSParagraphStyle)
    check("text below an image keeps its spacing", spacing.map { $0.lineHeightMultiple > 1 } == true, spacing as Any)
    pump(autosave)

    // Reopening, copying text with an image, search, tasks, titles.
    let id = store.currentNoteID!, saved = disk()
    notes.newNote()
    let line = "![](images/\(first))"
    pb.clearContents()
    pb.setString("a\n\(line)\nb", forType: .string)
    check("copied text brings its images along", tv.readSelection(from: pb, type: .string) && attachments().count == 1
          && tv.plainText == "a\n\(line)\nb", tv.plainText)
    tv.setSelectedRange(NSRange(location: 0, length: 4))
    pb.clearContents()
    pb.declareTypes([.string], owner: nil)
    _ = tv.writeSelection(to: pb, type: .string)
    check("copying writes the reference", pb.string(forType: .string) == "a\n\(line)\n", pb.string(forType: .string) as Any)
    delegate.setSearch("second")
    check("search opens the note", notes.openFirstMatch(focusList: false))
    pump()
    check("a reopened note shows its images", store.currentNoteID == id && attachments().count == 2 && tv.plainText == saved, tv.plainText)
    delegate.setSearch(String(first.prefix(8)))
    check("search ignores image file names", !notes.hasMatch)
    delegate.setSearch("")
    check("images on cards and archived tasks are kept", fm.fileExists(atPath: onCard.path) && fm.fileExists(atPath: onArchived.path))
    check("titles skip images", Store.title(from: "\(line)\nHello") == "Hello" && Store.title(from: line) == "Image")
    check("a note's images come along to its task", Store.taskParts(fromNote: "\(line)\nBuy\n\(line)\nmilk") == ("Buy", "\(line)\n\(line)\nmilk"),
          Store.taskParts(fromNote: "\(line)\nBuy\n\(line)\nmilk"))
    check("a reference to a missing file stays text",
          !Images.render("![](images/\(UUID().uuidString).png)", [:]).string.contains("\u{FFFC}"))

    // Resizing: drag the dot on the corner, real mouse events in the queue.
    let index = (tv.string as NSString).range(of: "\u{FFFC}").location
    let start = tv.imageFrame(at: index) ?? .zero
    check("the image has a frame", abs(start.width - 200) < 1 && abs(start.height - 100) < 1, start)
    tv.updateResizeHandle(at: NSPoint(x: start.midX, y: start.midY))
    let handle = tv.subviews.compactMap { $0 as? ResizeHandle }.first
    check("the handle shows on the corner", handle.map { !$0.isHidden && abs($0.frame.midX - start.maxX) < 1 && abs($0.frame.midY - start.maxY) < 1 } == true,
          handle?.frame as Any)
    func mouse(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: tv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    let corner = NSPoint(x: start.maxX, y: start.maxY)
    NSApp.postEvent(mouse(.leftMouseDragged, NSPoint(x: corner.x - 40, y: corner.y - 20)), atStart: false)
    NSApp.postEvent(mouse(.leftMouseDragged, NSPoint(x: corner.x - 80, y: corner.y - 40)), atStart: false)
    NSApp.postEvent(mouse(.leftMouseUp, NSPoint(x: corner.x - 80, y: corner.y - 40)), atStart: false)
    handle?.mouseDown(with: mouse(.leftMouseDown, corner))
    let small = tv.imageFrame(at: index) ?? .zero
    check("dragging the corner resizes, proportions kept", abs(small.width - 120) <= 1 && abs(small.height - 60) <= 1
          && small.origin == start.origin, small)
    pump(autosave)
    let sized = "![|120](images/\(first))"
    check("the size is saved in the note", disk().contains(sized), disk())
    check("a sized reference is still an image", Images.names(in: sized) == [first] && Images.strip(sized).isEmpty
          && Images.text(of: Images.render(sized, [:])) == sized)
    tv.undoManager!.undo()
    check("⌘Z undoes the resize", abs((tv.imageFrame(at: index) ?? .zero).width - 200) < 1 && tv.plainText == saved,
          tv.imageFrame(at: index) as Any)
    tv.undoManager!.redo()
    tv.updateResizeHandle(at: NSPoint(x: start.minX + 5, y: start.minY + 5))
    handle?.mouseDown(with: mouse(.leftMouseDown, corner, clicks: 2))
    check("double-clicking the dot restores the automatic size", tv.plainText == saved, tv.plainText)
    tv.updateResizeHandle(at: NSPoint(x: 5, y: 5))
    check("the handle hides away from images", handle?.isHidden == true)

    // ⌘S
    let out = dir.appendingPathComponent("out", isDirectory: true)
    try! fm.createDirectory(at: out, withIntermediateDirectories: true)
    try? Files.write(saved, to: out.appendingPathComponent("trip.md"))
    check("Save As copies the images too", fm.fileExists(atPath: out.appendingPathComponent("images/\(first)").path))

    split.setPosition(split.bounds.width, ofDividerAt: 0)
    let root = window.contentView as! RootView
    check("an image dropped elsewhere goes into the open note", root.performDragOperation(FakeDrag([photo]))
          && !split.notesHidden && store.currentNoteID == id && attachments().count == 3, attachments().count)
}
