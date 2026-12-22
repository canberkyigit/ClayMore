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
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            var left = promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }
            for promise in promises {
                promise.receivePromisedFiles(atDestination: temp, options: [:], operationQueue: .main) { url, error in
                    if error == nil { done([url]) } else { NSSound.beep() }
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
        let images = names.compactMap(NoteImage.init(name:))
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

    private func image(at event: NSEvent) -> NoteImage? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        // A click on the right half counts as after the image.
        return [index, index - 1].lazy.filter { $0 >= 0 && $0 < storage.length }
            .compactMap { storage.attribute(.attachment, at: $0, effectiveRange: nil) as? NoteImage }.first
    }

    /// Double-clicking an image opens it full size.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let image = image(at: event) {
            NSWorkspace.shared.open(Store.shared.imageURL(image.name))
        } else {
            super.mouseDown(with: event)
        }
    }

    // MARK: Pasteboard

    override func paste(_ sender: Any?) {
        if !pasteImages(from: .general) { super.paste(sender) }
    }

    /// Image files copied in Finder, or an image with no text next to it (apps like Excel offer both).
    func pasteImages(from pb: NSPasteboard) -> Bool {
        let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard files.isEmpty ? canPasteImage(from: pb) : files.allSatisfy(Images.isImage) else { return false }
        return Files.receive(pb) { [weak self] in self?.onDropFiles?($0, nil) }
    }

    private func canPasteImage(from pb: NSPasteboard) -> Bool {
        pb.availableType(from: [.png, .tiff]) != nil && pb.availableType(from: [.string]) == nil
    }

    // A plain-text view would disable Paste when there's only an image to paste.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), canPasteImage(from: .general) { return isEditable }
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
              let tiff = image.image?.tiffRepresentation,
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
        info.draggingSource as AnyObject? !== self && Files.canReceive(info.draggingPasteboard)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + Files.dragTypes }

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
