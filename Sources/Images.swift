import AppKit
import UniformTypeIdentifiers

/// Images inside notes and task descriptions. A note stays a plain .txt file: each image is a file in notes/images,
/// and the text refers to it with a Markdown line, `![](images/<id>.png)`, or `![|300](images/<id>.png)`
/// once it's been resized to 300 points wide (the way Obsidian writes it).
enum Images {
    static let maxSize = 50_000_000

    private static let reference = try! NSRegularExpression(
        pattern: #"!\[(?:\|(\d{1,4}))?\]\(images/([0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\.[A-Za-z0-9]{1,5})\)"#)

    static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    /// Copies an image file next to the notes; returns its new name.
    static func add(_ url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxSize else {
            throw Files.Failure(errorDescription: "“\(url.lastPathComponent)” is too large to add (over 50 MB).")
        }
        guard NSImage(contentsOf: url) != nil else {
            throw Files.Failure(errorDescription: "“\(url.lastPathComponent)” can’t be read as an image.")
        }
        return try Store.shared.addImage(Data(contentsOf: url), extension: url.pathExtension.lowercased())
    }

    /// Adds what it can; the rest comes back as error messages.
    static func addAll(_ urls: [URL]) -> (names: [String], errors: [String]) {
        var names: [String] = [], errors: [String] = []
        for url in urls {
            do { names.append(try add(url)) } catch { errors.append(error.localizedDescription) }
        }
        return (names, errors)
    }

    static func reference(_ name: String) -> String { "![](images/\(name))" }

    /// Image files copied in Finder, or an image with no text next to it (apps like Excel offer both).
    static func canPaste(from pb: NSPasteboard) -> Bool {
        let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard files.isEmpty else { return files.allSatisfy(isImage) }
        return pb.availableType(from: [.png, .tiff]) != nil && pb.availableType(from: [.string]) == nil
    }

    /// The image on the pasteboard as PNG, e.g. a copied screenshot.
    static func pngData(on pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        guard let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Names of the images a text refers to.
    static func names(in text: String) -> [String] {
        guard text.contains("](images/") else { return [] }
        let ns = text as NSString
        return reference.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 2)) }
    }

    /// The text without its images, for titles, search and tasks.
    static func strip(_ text: String) -> String {
        guard text.contains("](images/") else { return text }
        return reference.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
    }

    /// Text → what the editor shows: references whose file exists become images.
    static func render(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: attributes)
        guard text.contains("](images/") else { return out }
        let ns = text as NSString
        for match in reference.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let width = match.range(at: 1).location == NSNotFound ? nil : Double(ns.substring(with: match.range(at: 1)))
            guard let image = NoteImage(name: ns.substring(with: match.range(at: 2)), width: width.map { CGFloat($0) }) else { continue }
            out.replaceCharacters(in: match.range, with: image.string(attributes))
        }
        return out
    }

    /// What the editor shows → text.
    static func text(of string: NSAttributedString) -> String {
        guard string.string.contains("\u{FFFC}") else { return string.string }
        let out = NSMutableString(string: string.string)
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length), options: .reverse) { value, range, _ in
            guard let image = value as? NoteImage else { return }
            // The same image twice in a row is one attribute run of several characters.
            out.replaceCharacters(in: range, with: String(repeating: image.reference, count: range.length))
        }
        return out as String
    }
}

/// Small versions of images for the cards, loaded off the main thread.
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()
    /// Files that can't be read; not tried again on every redraw.
    private static var failed = Set<String>()

    /// The thumbnail if it's loaded; otherwise starts loading it and calls `loaded` when it's there.
    static func image(_ name: String, loaded: @escaping () -> Void) -> NSImage? {
        if let image = cache.object(forKey: name as NSString) { return image }
        guard !failed.contains(name) else { return nil }
        let url = Store.shared.imageURL(name)
        DispatchQueue.global(qos: .userInitiated).async {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 900] as CFDictionary
            let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
                .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            DispatchQueue.main.async {
                if let image { cache.setObject(image, forKey: name as NSString) } else { failed.insert(name) }
                loaded()
            }
        }
        return nil
    }
}

/// An image in the editor, scaled down to fit.
final class NoteImage: NSTextAttachment {
    let name: String
    /// Width the user chose, in points; nil fits the image to the editor.
    var width: CGFloat?
    static let minWidth: CGFloat = 40
    private static let maxHeight: CGFloat = 420

    var reference: String { "![\(width.map { "|\(Int($0))" } ?? "")](images/\(name))" }

    init?(name: String, width: CGFloat? = nil) {
        guard let picture = NSImage(contentsOf: Store.shared.imageURL(name)) else { return nil }
        self.name = name
        self.width = width
        super.init(data: nil, ofType: nil)
        image = picture
    }

    required init?(coder: NSCoder) { fatalError() }

    func string(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let s = NSMutableAttributedString(attachment: self)
        var attributes = attributes
        attributes[.paragraphStyle] = NSParagraphStyle.default // the text's line spacing would scale with the image
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return .zero }
        let available = max(Self.minWidth, (textContainer?.size.width ?? proposedLineFragment.width) - 2 * (textContainer?.lineFragmentPadding ?? 0))
        let scale = width.map { min(max($0, Self.minWidth), available) / size.width }
            ?? min(1, available / size.width, Self.maxHeight / size.height)
        return CGRect(x: 0, y: 0, width: floor(size.width * scale), height: floor(size.height * scale))
    }
}

/// The dot on the corner of the image under the mouse. Dragging it resizes the image, keeping its proportions;
/// double-clicking it goes back to the automatic size.
final class ResizeHandle: NSView {
    static let size: CGFloat = 20 // easier to grab than the dot it draws
    var onDrag: ((NSEvent) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5))
        NSColor.controlAccentColor.setFill()
        dot.fill()
        NSColor.white.setStroke()
        dot.lineWidth = 1.5
        dot.stroke()
    }

    override func resetCursorRects() {
        if #available(macOS 15, *) {
            addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onDrag?(event) }
}
