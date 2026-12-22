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

    static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    static func dropped(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

/// The window's content view: files dropped anywhere on it open as notes.
final class RootView: NSView {
    var onDropFiles: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { Files.dropped(sender).isEmpty ? [] : .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Files.dropped(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}

/// The note editor. A plain NSTextView would insert a dropped file's path; this opens the file.
final class EditorTextView: NSTextView {
    var onDropFiles: (([URL]) -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Files.dropped(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Files.dropped(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Files.dropped(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Files.dropped(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        onDropFiles?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, !Files.dropped(sender).isEmpty { return }
        super.concludeDragOperation(sender)
    }
}
