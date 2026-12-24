import AppKit

extension NSPasteboard.PasteboardType {
    static let claymoreTask = NSPasteboard.PasteboardType("com.claymore.task")
    /// Full text of a note dragged from the notes list.
    static let claymoreNote = NSPasteboard.PasteboardType("com.claymore.note")
}

/// A task card. Drawn directly (no subviews) so rows stay cheap to create and scroll.
final class CardView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("card")

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 12)
    private static let padX: CGFloat = 12
    private static let padY: CGFloat = 9
    /// Space above and below the hairline between title and description.
    private static let dividerPad: CGFloat = 6
    private static let marginX: CGFloat = 2
    private static let marginY: CGFloat = 3
    private static let maxTitleLines: CGFloat = 4
    private static let maxDetailLines: CGFloat = 3
    private static let titleLine = NSLayoutManager().defaultLineHeight(for: titleFont)
    private static let detailLine = NSLayoutManager().defaultLineHeight(for: detailFont)

    var task = TaskItem(title: "")
    var isDone = false

    override var isFlipped: Bool { true }

    private static func displayTitle(_ t: TaskItem) -> String {
        t.title.isEmpty ? "Untitled" : t.title
    }

    private static func measure(_ s: String, font: NSFont, width: CGFloat, line: CGFloat, maxLines: CGFloat) -> CGFloat {
        let r = (s as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font])
        return min(ceil(r.height), ceil(line * maxLines))
    }

    private static let imageGap: CGFloat = 8
    private static func imageHeight(_ width: CGFloat) -> CGFloat { floor(max(96, min(width * 0.5, 170))) }

    /// The description without its images, which are shown below it.
    private static func text(_ t: TaskItem) -> String {
        guard !Images.names(in: t.detail).isEmpty else { return t.detail }
        return Images.strip(t.detail).components(separatedBy: .newlines)
            .filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
    }

    private static func textWidth(_ rowWidth: CGFloat) -> CGFloat {
        max(40, rowWidth - 2 * marginX - 2 * padX)
    }

    private static let progressGap: CGFloat = 7
    private static let progressLine: CGFloat = 14

    /// Heights already worked out, with what they were for. Measuring text is most of the work of reloading a column.
    private static var heights: [UUID: (title: String, detail: String, width: CGFloat, height: CGFloat)] = [:]

    static func height(for t: TaskItem, width: CGFloat) -> CGFloat {
        if let known = heights[t.id], known.width == width, known.title == t.title, known.detail == t.detail { return known.height }
        if heights.count > 5000 { heights = [:] } // deleted tasks, other workspaces
        let height = measuredHeight(for: t, width: width)
        heights[t.id] = (t.title, t.detail, width, height)
        return height
    }

    static func measuredHeight(for t: TaskItem, width: CGFloat) -> CGFloat {
        let w = textWidth(width)
        var h = 2 * marginY + 2 * padY
            + measure(displayTitle(t), font: titleFont, width: w, line: titleLine, maxLines: maxTitleLines)
        let text = text(t)
        if !text.isEmpty {
            h += 2 * dividerPad + 1 + measure(text, font: detailFont, width: w, line: detailLine, maxLines: maxDetailLines)
        }
        if Checklist.progress(in: t.detail) != nil { h += progressGap + progressLine }
        if !Images.names(in: t.detail).isEmpty { h += imageGap + imageHeight(w) }
        return ceil(h)
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = isInSelectedRow
        let card = bounds.insetBy(dx: Self.marginX, dy: Self.marginY)
        Draw.roundedBox(card, radius: 9, fill: Theme.card,
                        stroke: selected || isInDropTargetRow ? .controlAccentColor : Theme.cardBorder)
        if let color = Theme.priorityColor(task.priority) {
            color.setFill()
            let stripe = NSRect(x: card.minX + 5, y: card.minY + Self.padY, width: 3, height: card.height - 2 * Self.padY)
            NSBezierPath(roundedRect: stripe, xRadius: 1.5, yRadius: 1.5).fill()
        }

        let w = Self.textWidth(bounds.width)
        let x = card.minX + Self.padX
        var y = card.minY + Self.padY

        let title = Self.displayTitle(task)
        var titleAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.titleFont,
            .foregroundColor: (isDone || task.title.isEmpty) ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        if isDone { titleAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let th = Self.measure(title, font: Self.titleFont, width: w, line: Self.titleLine, maxLines: Self.maxTitleLines)
        Draw.text(title, in: NSRect(x: x, y: y, width: w, height: th), titleAttrs)

        y += th
        let text = Self.text(task)
        if !text.isEmpty { y = drawText(text, x: x, y: y, width: w) }
        if let progress = Checklist.progress(in: task.detail) {
            drawProgress(progress, at: NSPoint(x: x, y: y + Self.progressGap))
            y += Self.progressGap + Self.progressLine
        }
        let images = Images.names(in: task.detail)
        if !images.isEmpty {
            drawImages(images, in: NSRect(x: x, y: y + Self.imageGap, width: w, height: Self.imageHeight(w)))
        }
    }

    /// "☑ 3/5": how much of the description's checklist is done. Green once it all is.
    private func drawProgress(_ progress: (done: Int, total: Int), at origin: NSPoint) {
        let color = progress.done == progress.total ? Theme.accents[2] : NSColor.secondaryLabelColor
        let icon = NSImage(systemSymbolName: progress.done == progress.total ? "checkmark.square.fill" : "checkmark.square", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: progress.done == progress.total ? [.white, color] : [color])))
        let size = icon?.size ?? .zero
        icon?.draw(in: NSRect(x: origin.x, y: origin.y + floor((Self.progressLine - size.height) / 2), width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        ("\(progress.done)/\(progress.total)" as NSString).draw(at: NSPoint(x: origin.x + size.width + 5, y: origin.y), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: color,
        ])
    }

    /// The hairline and the description under it; returns where they end.
    private func drawText(_ text: String, x: CGFloat, y top: CGFloat, width w: CGFloat) -> CGFloat {
        var y = top + Self.dividerPad
        Theme.cardBorder.setFill()
        NSRect(x: x, y: y, width: w, height: 1).fill()
        y += 1 + Self.dividerPad
        let dh = Self.measure(text, font: Self.detailFont, width: w, line: Self.detailLine, maxLines: Self.maxDetailLines)
        Draw.text(text, in: NSRect(x: x, y: y, width: w, height: dh),
                  [.font: Self.detailFont, .foregroundColor: NSColor.secondaryLabelColor])
        return y + dh
    }

    /// The first image, cropped to fill, and how many more there are.
    private func drawImages(_ names: [String], in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        Theme.inputBG.setFill()
        rect.fill()
        if let image = Thumbnails.image(names[0], loaded: { [weak self] in self?.needsDisplay = true }) {
            let size = image.size, scale = max(rect.width / size.width, rect.height / size.height)
            let part = NSSize(width: rect.width / scale, height: rect.height / scale)
            image.draw(in: rect, from: NSRect(x: (size.width - part.width) / 2, y: (size.height - part.height) / 2, width: part.width, height: part.height),
                       operation: .sourceOver, fraction: isDone ? 0.5 : 1, respectFlipped: true, hints: nil)
        }
        guard names.count > 1 else { return }
        let more = NSAttributedString(string: "+\(names.count - 1)", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = more.size()
        let pill = NSRect(x: rect.maxX - size.width - 18, y: rect.maxY - 24, width: size.width + 12, height: 18)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
        more.draw(at: NSPoint(x: pill.minX + 6, y: pill.minY + (18 - size.height) / 2))
    }
}

final class CardTableView: NSTableView {
    weak var column: ColumnView?

    // ⌘V, when there's an image to add to the selected card.
    @objc func paste(_ sender: Any?) { _ = column?.pasteImages(from: .general) }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return selectedRow >= 0 && Images.canPaste(from: .general) }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 51, 117: column?.deleteSelected()                         // delete, fwd-delete
        case 36, 76: column?.editSelected()                            // return, enter
        case 123: cmd ? column?.shiftSelected(-1) : column?.focusNeighbor(-1) // ←
        case 124: cmd ? column?.shiftSelected(1) : column?.focusNeighbor(1)   // →
        case 126 where selectedRow <= 0: column?.focusAddField()       // ↑ at top
        case 53: deselectAll(nil)                                      // esc
        default: super.keyDown(with: event)
        }
    }

    // Card heights depend on width, so re-measure when the column is resized.
    // Deferred: the table may be mid-layout when its frame changes.
    private var heightsPending = false

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        guard widthChanged, numberOfRows > 0, !heightsPending else { return }
        heightsPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            heightsPending = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                self.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<self.numberOfRows))
            }
        }
    }
}
