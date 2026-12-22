import AppKit

/// Dates as the app shows them: "Today at 14:03", "22 Dec 2026 at 14:03".
enum Dates {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB") // the app is in English
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static func text(_ date: Date) -> String { formatter.string(from: date) }
}

/// "Info" in the context menus of notes and cards: when it was created and last edited.
enum InfoMenu {
    /// nil dates are from before the app kept them.
    static func item(created: Date?, edited: Date?) -> NSMenuItem {
        // A new note or task has never been edited; saving its first text isn't an edit.
        let untouched = created != nil && (edited ?? .distantPast) <= created!.addingTimeInterval(1)
        let info = NSMenuItem()
        info.view = InfoView(rows: [
            ("Created", created.map(Dates.text) ?? "Not recorded"),
            ("Edited", untouched ? "Never" : edited.map(Dates.text) ?? "Not recorded"),
        ])
        let item = NSMenuItem(title: "Info", action: nil, keyEquivalent: "")
        item.submenu = NSMenu()
        item.submenu?.addItem(info)
        return item
    }
}

/// Labels and values in two columns. Plain menu items would be grayed out, as there's nothing to click.
final class InfoView: FlippedView {
    let rows: [(label: String, value: String)]
    private static let font = NSFont.menuFont(ofSize: 13)
    private static let rowHeight: CGFloat = 20
    private static let labelWidth: CGFloat = 62

    init(rows: [(label: String, value: String)]) {
        self.rows = rows
        let widest = rows.map { ($0.value as NSString).size(withAttributes: [.font: Self.font]).width }.max() ?? 0
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(14 + Self.labelWidth + widest + 16),
                                 height: CGFloat(rows.count) * Self.rowHeight + 6))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        for (i, row) in rows.enumerated() {
            let y = 3 + CGFloat(i) * Self.rowHeight + 2
            (row.label as NSString).draw(at: NSPoint(x: 14, y: y),
                                         withAttributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])
            (row.value as NSString).draw(at: NSPoint(x: 14 + Self.labelWidth, y: y),
                                         withAttributes: [.font: Self.font, .foregroundColor: NSColor.labelColor])
        }
    }
}
