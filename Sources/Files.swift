import AppKit

/// Files opened from outside (dropped on the window or the Dock icon) and notes saved with ⌘S.
enum Files {
    static let maxSize = 10_000_000
    /// How much of a file that isn't text is shown.
    static let hexLimit = 64 * 1024

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The file's text and the path to remember for it. The extension doesn't matter, only the contents:
    /// anything that isn't text comes back as a hex dump, under its own name so ⌘S can't suggest overwriting the original.
    static func read(_ url: URL) throws -> (text: String, path: String) {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if info.isDirectory == true { throw Failure(errorDescription: "“\(url.lastPathComponent)” is a folder.") }
        if (info.fileSize ?? 0) > maxSize {
            throw Failure(errorDescription: "“\(url.lastPathComponent)” is too large to open as a note (over 10 MB).")
        }
        let data = try Data(contentsOf: url)
        if let text = decode(data) { return (text, url.path) }
        return (hexDump(data), url.path + ".hex")
    }

    /// nil if the data doesn't look like text.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if data.contains(0) { return nil }
        if let text = String(data: data, encoding: .utf8) { return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text }
        // Older single-byte files: Windows Turkish covers Western European text too.
        let controls = data.filter { $0 < 32 && ![9, 10, 12, 13, 27].contains($0) }.count
        guard controls * 100 < data.count else { return nil }
        return String(data: data, encoding: .windowsCP1254) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func hexDump(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        for (i, byte) in data.prefix(hexLimit).enumerated() {
            if i > 0 { if i % 16 == 0 { out.append(10) } else if i % 2 == 0 { out.append(32) } }
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 15)])
        }
        let note = data.count > hexLimit ? "\n\n(first 64 KB of \(data.count) bytes)" : ""
        return String(decoding: out, as: UTF8.self) + note
    }

    /// Suggested name for ⌘S: the original file's name, or the note's title as .txt.
    static func suggestedName(for meta: NoteMeta) -> String {
        if let file = meta.file { return (file as NSString).lastPathComponent }
        let name = meta.title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        return (name.isEmpty ? "Untitled" : name) + ".txt"
    }

    /// Writes the text, and any images it refers to in an "images" folder next to it, so the references work there too.
    static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        let names = Images.names(in: text)
        guard !names.isEmpty else { return }
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names {
            let copy = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: Store.shared.imageURL(name), to: copy) }
        }
    }

    static func showErrors(_ errors: [String], title: String? = nil, in window: NSWindow?) {
        guard !errors.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = title ?? (errors.count == 1 ? "Couldn’t open the file" : "Couldn’t open \(errors.count) files")
        alert.informativeText = errors.joined(separator: "\n")
        alert.beginSheetModal(for: window)
    }

    /// Drags the window takes: files, and images from other apps (a screenshot's thumbnail, a picture in a browser).
    static let dragTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    static func canReceive(_ pb: NSPasteboard) -> Bool { pb.availableType(from: dragTypes) != nil }

    /// Hands over what was dropped as files. Images and promised files exist only until `done` returns.
    static func receive(_ pb: NSPasteboard, done: @escaping ([URL]) -> Void) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            done(urls)
            return true
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ClayMore-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)) != nil else { return false }
        let store = Store.shared
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            var left = promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }
            for promise in promises {
                promise.receivePromisedFiles(atDestination: temp, options: [:], operationQueue: .main) { url, error in
                    // Not into another workspace, if that was opened meanwhile.
                    if error == nil, store === Store.shared { done([url]) } else { NSSound.beep() }
                    left -= 1
                    if left == 0 { try? FileManager.default.removeItem(at: temp) }
                }
            }
            return true
        }
        defer { try? FileManager.default.removeItem(at: temp) }
        let url = temp.appendingPathComponent("image.png")
        guard let png = Images.pngData(on: pb), (try? png.write(to: url)) != nil else { return false }
        done([url])
        return true
    }
}

/// The window's content view: files dropped anywhere on it open as notes; images go into the open note.
final class RootView: NSView {
    var onDropFiles: (([URL], Int?) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Files.dragTypes)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Files.canReceive(sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Files.receive(sender.draggingPasteboard) { [weak self] in self?.onDropFiles?($0, nil) }
    }
}

/// The note editor: plain text, plus images on lines of their own.
final class EditorTextView: NSTextView {
    /// Dropped files, and the character they were dropped at.
    var onDropFiles: (([URL], Int?) -> Void)?
    var baseAttributes: [NSAttributedString.Key: Any] = [:]

    /// The note's text as it's saved.
    var plainText: String { Images.text(of: textStorage!) }

    func plainText(in range: NSRange) -> String { Images.text(of: textStorage!.attributedSubstring(from: range)) }

    // MARK: Images

    /// Puts images below the line at `index` (or the cursor), on that line if it's blank. The cursor ends up after them.
    func insertImages(_ names: [String], at index: Int? = nil) {
        let images = names.compactMap { NoteImage(name: $0) }
        guard !images.isEmpty else { return }
        let text = string as NSString
        let at = min(index ?? NSMaxRange(selectedRange()), text.length)
        var start = 0, end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: at, length: 0))
        let blank = text.substring(with: NSRange(location: start, length: end - start)).allSatisfy(\.isWhitespace)
        let newline = NSAttributedString(string: "\n", attributes: baseAttributes)
        let new = NSMutableAttributedString()
        for (i, image) in images.enumerated() {
            if i > 0 || !blank { new.append(newline) }
            new.append(image.string(baseAttributes))
        }
        let atEnd = end == text.length
        if atEnd { new.append(newline) }
        let range = blank ? NSRange(location: start, length: end - start) : NSRange(location: end, length: 0)
        breakUndoCoalescing()
        replace(range, with: new)
        setSelectedRange(NSRange(location: range.location + new.length + (atEnd ? 0 : 1), length: 0))
        typingAttributes = baseAttributes
        scrollRangeToVisible(selectedRange())
    }

    private func replace(_ range: NSRange, with new: NSAttributedString) {
        guard shouldChangeText(in: range, replacementString: new.string) else { return }
        textStorage?.replaceCharacters(in: range, with: new)
        didChangeText()
    }

    private func image(at index: Int) -> NoteImage? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        return storage.attribute(.attachment, at: index, effectiveRange: nil) as? NoteImage
    }

    /// Where the image at `index` is drawn, in this view's coordinates.
    func imageFrame(at index: Int) -> NSRect? {
        guard image(at: index) != nil, let layout = textLayoutManager,
              let location = layout.location(layout.documentRange.location, offsetBy: index) else { return nil }
        var found: NSTextLayoutFragment?
        layout.enumerateTextLayoutFragments(from: location, options: .ensuresLayout) { found = $0; return false }
        guard let fragment = found else { return nil }
        let frame = fragment.frameForTextAttachment(at: location)
        guard !frame.isEmpty else { return nil }
        let origin = fragment.layoutFragmentFrame.origin
        return frame.offsetBy(dx: origin.x + textContainerOrigin.x, dy: origin.y + textContainerOrigin.y)
    }

    /// The image under a point; `margin` widens it so its corner handle can be reached.
    private func imageIndex(at point: NSPoint, margin: CGFloat = 0) -> Int? {
        let index = characterIndexForInsertion(at: point)
        // The right half of an image counts as after it.
        return [index, index - 1].first { imageFrame(at: $0)?.insetBy(dx: -margin, dy: -margin).contains(point) == true }
    }

    private var watchesImages = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !watchesImages else { return }
        watchesImages = true
        NotificationCenter.default.addObserver(self, selector: #selector(imageLoaded(_:)), name: NoteImage.didLoad, object: nil)
    }

    /// Draws an image that has just been loaded, if it's in this text.
    @objc private func imageLoaded(_ notification: Notification) {
        guard let storage = textStorage, let loaded = notification.object as? NoteImage else { return }
        var ranges: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value as? NoteImage === loaded { ranges.append(range) }
        }
        for range in ranges { storage.edited(.editedAttributes, range: range, changeInLength: 0) }
    }

    // MARK: Checklists

    /// The checklist box under a point.
    private func checkbox(at point: NSPoint) -> (box: NSRange, done: Bool)? {
        guard isEditable, let window else { return nil }
        let text = string as NSString
        let start = text.lineRange(for: NSRange(location: min(characterIndexForInsertion(at: point), text.length), length: 0)).location
        // The box is at the start of the line, however long that is.
        let head = text.substring(with: NSRange(location: start, length: min(60, text.length - start)))
        let line = head.prefix { !$0.isNewline }
        guard let found = Checklist.items(in: String(line)).first else { return nil }
        let box = NSRange(location: start + found.box.location, length: found.box.length)
        let rect = convert(window.convertFromScreen(firstRect(forCharacterRange: box, actualRange: nil)), from: nil)
        guard rect.insetBy(dx: -3, dy: -2).contains(point) else { return nil }
        return (box, found.done)
    }

    /// Ticks or unticks the box under a point. The cursor stays where it is.
    func toggleChecklistItem(at point: NSPoint) -> Bool {
        guard let item = checkbox(at: point) else { return false }
        let selection = selectedRange()
        breakUndoCoalescing()
        replace(NSRange(location: item.box.location + 1, length: 1), with: NSAttributedString(string: item.done ? " " : "x", attributes: baseAttributes))
        setSelectedRange(selection)
        undoManager?.setActionName(item.done ? "Uncheck" : "Check")
        styleChecklists(in: (string as NSString).lineRange(for: item.box))
        return true
    }

    /// Colors the boxes and strikes out what's done, in whole lines.
    func styleChecklists(in range: NSRange? = nil) {
        guard let storage = textStorage else { return }
        let range = range ?? NSRange(location: 0, length: storage.length)
        let items = Checklist.items(in: storage.string, range: range)
        var old: [NSRange] = []
        storage.enumerateAttribute(.claymoreChecklist, in: range) { value, range, _ in if value != nil { old.append(range) } }
        guard !items.isEmpty || !old.isEmpty else { return }
        storage.beginEditing()
        for range in old {
            storage.removeAttribute(.claymoreChecklist, range: range)
            storage.removeAttribute(.strikethroughStyle, range: range)
            storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
        }
        for item in items {
            storage.addAttribute(.claymoreChecklist, value: true, range: item.line)
            if item.done {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor],
                                      range: item.text)
            }
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: item.box)
        }
        storage.endEditing()
    }

    // MARK: Resizing images

    private lazy var resizeHandle: ResizeHandle = {
        let handle = ResizeHandle(frame: NSRect(x: 0, y: 0, width: ResizeHandle.size, height: ResizeHandle.size))
        handle.onDrag = { [weak self] in self?.resizeImage(with: $0) }
        handle.isHidden = true
        addSubview(handle)
        return handle
    }()
    /// The image the handle is on.
    private var handleIndex: Int?

    /// Shows the handle on the image under the mouse, or hides it.
    func updateResizeHandle(at point: NSPoint?) {
        // Most notes have no images: don't look anything up on every mouse move.
        guard isEditable, handleIndex != nil || string.contains("\u{FFFC}") else { return }
        handleIndex = point.flatMap { imageIndex(at: $0, margin: ResizeHandle.size / 2) }
        guard let index = handleIndex, let frame = imageFrame(at: index) else {
            handleIndex = nil
            resizeHandle.isHidden = true
            return
        }
        resizeHandle.setFrameOrigin(NSPoint(x: frame.maxX - ResizeHandle.size / 2, y: frame.maxY - ResizeHandle.size / 2))
        resizeHandle.isHidden = false
    }

    private func resizeImage(with event: NSEvent) {
        guard let window, let index = handleIndex, let image = image(at: index), let frame = imageFrame(at: index) else { return }
        let original = image.width
        var width = original
        if event.clickCount == 2 {
            width = nil
        } else {
            let start = convert(event.locationInWindow, from: nil)
            let available = (textContainer?.size.width ?? bounds.width) - 2 * (textContainer?.lineFragmentPadding ?? 0)
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
                let p = convert(next.locationInWindow, from: nil)
                // Follow whichever direction the mouse moved further in.
                let dx = p.x - start.x, dy = (p.y - start.y) * frame.width / frame.height
                let wanted = frame.width + (abs(dx) > abs(dy) ? dx : dy)
                width = max(NoteImage.minWidth, min(wanted, available)).rounded()
                image.width = width
                textStorage?.edited(.editedAttributes, range: NSRange(location: index, length: 1), changeInLength: 0)
                layoutSubtreeIfNeeded()
                if let now = imageFrame(at: index) {
                    resizeHandle.setFrameOrigin(NSPoint(x: now.maxX - ResizeHandle.size / 2, y: now.maxY - ResizeHandle.size / 2))
                }
            }
        }
        // The drag changed the image in place; swap in a resized copy so ⌘Z has the old one to go back to.
        image.width = original
        guard width != original, let resized = NoteImage(name: image.name, width: width) else { return }
        breakUndoCoalescing()
        let selection = selectedRange()
        replace(NSRange(location: index, length: 1), with: resized.string(baseAttributes))
        setSelectedRange(selection)
        undoManager?.setActionName("Resize Image")
        updateResizeHandle(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(where: { $0.userInfo?["images"] != nil }) {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: ["images": true]))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateResizeHandle(at: point)
        if checkbox(at: point) != nil { NSCursor.pointingHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateResizeHandle(at: nil)
    }

    // Typing, switching notes and resizing the window all move images.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if handleIndex != nil { updateResizeHandle(at: nil) }
    }

    override func didChangeText() {
        super.didChangeText()
        if handleIndex != nil { updateResizeHandle(at: nil) }
    }

    /// A click on a checklist's box ticks it; double-clicking an image opens it full size.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.isDisjoint(with: [.shift, .command, .control, .option]),
           toggleChecklistItem(at: convert(event.locationInWindow, from: nil)) { return }
        if event.clickCount == 2, let image = imageIndex(at: convert(event.locationInWindow, from: nil)).flatMap(image(at:)) {
            NSWorkspace.shared.open(Store.shared.imageURL(image.name))
        } else {
            super.mouseDown(with: event)
        }
    }

    // MARK: Pasteboard

    override func paste(_ sender: Any?) {
        if !pasteImages(from: .general) { super.paste(sender) }
    }

    func pasteImages(from pb: NSPasteboard) -> Bool {
        Images.canPaste(from: pb) && Files.receive(pb) { [weak self] in self?.onDropFiles?($0, nil) }
    }

    // A plain-text view would disable Paste when there's only an image to paste.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), Images.canPaste(from: .general) { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    // Copied or dragged text carries its images as references, which turn back into images here.
    override func writeSelection(to pb: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let text = plainText(in: selectedRange())
        guard type == .string, !Images.names(in: text).isEmpty else { return super.writeSelection(to: pb, type: type) }
        return pb.setString(text, forType: .string)
    }

    override func readSelection(from pb: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let text = pb.string(forType: .string), !Images.names(in: text).isEmpty else {
            return super.readSelection(from: pb, type: type)
        }
        let range = rangeForUserTextChange
        guard range.location != NSNotFound else { return false }
        let new = Images.render(text, baseAttributes)
        breakUndoCoalescing()
        replace(range, with: new)
        setSelectedRange(NSRange(location: range.location + new.length, length: 0))
        return true
    }

    /// A lone image is copied as an image, so it can be pasted into other apps.
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length == 1, let image = textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NoteImage,
              let tiff = NSImage(contentsOf: Store.shared.imageURL(image.name))?.tiffRepresentation, // all of it, not what's shown
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            super.copy(sender)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        insertText("", replacementRange: selectedRange())
    }

    // MARK: Drops

    // Text dragged within the editor or from other apps is left to NSTextView.
    private func takes(_ info: NSDraggingInfo) -> Bool {
        isEditable && info.draggingSource as AnyObject? !== self && Files.canReceive(info.draggingPasteboard)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        isEditable ? super.acceptableDragTypes + Files.dragTypes : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        takes(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        takes(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        takes(sender) ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takes(sender) else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        return Files.receive(sender.draggingPasteboard) { [weak self] in self?.onDropFiles?($0, index) }
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, takes(sender) { return }
        super.concludeDragOperation(sender)
    }
}
