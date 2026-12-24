import AppKit

/// A saved file, as far as it can be told. "There's none" and "it can't be read just now" are very different things.
enum SavedFile {
    case data(Data), missing, unreadable

    /// Tries a few times if it's there but won't open.
    static func read(_ url: URL, tries: Int = 3) -> SavedFile {
        for i in 1...tries {
            do { return .data(try Data(contentsOf: url)) } catch CocoaError.fileReadNoSuchFile { return .missing } catch {
                if i < tries { usleep(30_000) }
            }
        }
        return .unreadable
    }

    /// Where a file that can't be used is kept, next to where it was.
    static func aside(_ url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent, folder = url.deletingLastPathComponent()
        var n = Int(Date().timeIntervalSince1970)
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name).unreadable-\(n).json").path) { n += 1 }
        return folder.appendingPathComponent("\(name).unreadable-\(n).json")
    }
}

/// Writes a store's files off the main thread. What can't be written is kept and tried again until it can, so a full disk
/// or a locked folder never quietly costs anything.
final class Saver {
    /// Posted on the main thread when saving starts to fail, or works again.
    static let didChange = Notification.Name("ClayMoreSavingDidChange")

    /// Serial: a sync flush is never overwritten by an older async write.
    let io = DispatchQueue(label: "claymore.io", qos: .utility)
    private let lock = NSLock()
    private var unsaved: [URL: (data: Data, version: Int)] = [:]
    private var failed: [URL: Error] = [:]
    /// Files that were there but couldn't be read. They're moved aside before anything is written in their place.
    private var unread = Set<URL>()
    private var version = 0

    /// Why something isn't on disk, or nil if all is well.
    var error: Error? { lock.withLock { failed.values.first } }

    /// What's still to be written to a file.
    func pending(_ url: URL) -> Data? { lock.withLock { unsaved[url]?.data } }

    func keepAside(_ url: URL) { lock.withLock { _ = unread.insert(url) } }

    func write(_ data: Data, to url: URL, sync: Bool) {
        let version = lock.withLock {
            self.version += 1
            unsaved[url] = (data, self.version)
            return self.version
        }
        let work = { self.attempt(data, version, url) }
        sync ? io.sync(execute: work) : io.async(execute: work)
    }

    func delete(_ url: URL) {
        let wasFailing = lock.withLock {
            unsaved[url] = nil
            return failed.removeValue(forKey: url) != nil
        }
        if wasFailing { changed() }
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Has another go at everything that failed.
    func retry(sync: Bool) {
        let work = { [self] in
            let again = lock.withLock { failed.keys.compactMap { url in unsaved[url].map { (url, $0) } } }
            for (url, item) in again {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                attempt(item.data, item.version, url)
            }
        }
        sync ? io.sync(execute: work) : io.async(execute: work)
    }

    private func attempt(_ data: Data, _ version: Int, _ url: URL) {
        let changed: Bool
        do {
            if lock.withLock({ unread.contains(url) }) {
                do { try FileManager.default.moveItem(at: url, to: SavedFile.aside(url)) } catch CocoaError.fileNoSuchFile {}
                lock.withLock { _ = unread.remove(url) }
            }
            try data.write(to: url, options: .atomic)
            changed = lock.withLock {
                if unsaved[url]?.version == version { unsaved[url] = nil }
                return failed.removeValue(forKey: url) != nil
            }
        } catch {
            changed = lock.withLock {
                // Deleted meanwhile: nothing to save any more.
                guard unsaved[url] != nil else { return false }
                return failed.updateValue(error, forKey: url) == nil
            }
        }
        if changed { self.changed() }
    }

    private func changed() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// The reason, for "Not saved: …".
    static func reason(_ error: Error) -> String {
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace?: "the disk is full"
        case .fileWriteNoPermission?, .fileWriteVolumeReadOnly?: "ClayMore can’t write to its folder"
        default: "the disk didn’t take it"
        }
    }
}

/// Sits at the bottom of the window for as long as something can't be saved.
final class SaveWarning: FlippedView {
    static let size = NSSize(width: 470, height: 38)
    var onRetry: (() -> Void)?
    private(set) var text = ""
    private let button = FlatButton(title: "Try Now", style: .destructive)
    private static let icon = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Not saved")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed])))

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.target = self
        button.action = #selector(retry)
        button.frame = NSRect(x: bounds.width - 8 - 70, y: 7, width: 70, height: 24)
        addSubview(button)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func retry() { onRetry?() }

    func show(_ error: Error?) {
        isHidden = error == nil
        guard let error else { return }
        text = "Not saved: \(Saver.reason(error)). Retrying…"
        setAccessibilityLabel(text)
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        Draw.roundedBox(bounds, radius: 10, fill: Theme.card, stroke: .systemRed)
        if let icon = Self.icon {
            icon.draw(in: NSRect(x: 12, y: floor((bounds.height - icon.size.height) / 2), width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        Draw.text(text, in: NSRect(x: 38, y: 11, width: button.frame.minX - 38 - 8, height: 17),
                  [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.labelColor])
    }
}
