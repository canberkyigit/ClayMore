import AppKit

/// Board | Notes. Dragging the divider most of the way to either side hides that side completely;
/// dragging in from the same window edge brings it back. The state is remembered between launches.
final class MainSplitView: NSSplitView, NSSplitViewDelegate {
    private let board: BoardView
    private let notes: NotesView
    /// Called when a side gets hidden or shown.
    var onPanesChanged: (() -> Void)?
    /// Divider position while both sides were last visible.
    private var lastPosition: CGFloat?
    private var hiddenPanes = (board: false, notes: false)

    private static let minBoard: CGFloat = 480
    private static let minNotes: CGFloat = 420 // note list + a usable editor
    /// Grab area along the window edge while a side is hidden: the panels' outer margin.
    private static let edgeGrip: CGFloat = 12

    var boardHidden: Bool { isSubviewCollapsed(board) }
    var notesHidden: Bool { isSubviewCollapsed(notes) }

    init(frame: NSRect, board: BoardView, notes: NotesView) {
        self.board = board
        self.notes = notes
        super.init(frame: frame)
        isVertical = true
        dividerStyle = .thin
        delegate = self
        addSubview(board)
        addSubview(notes)
        autosaveName = "ClayMoreSplit"
        panesMayHaveChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Layer-backed split views draw the divider themselves (drawDivider isn't called), so keep it
    // invisible and let BoardView draw a separator limited to the panels' height.
    override var dividerColor: NSColor { Theme.windowBG }

    func showBoard() { if boardHidden { showBoth() } }
    func showNotes() { if notesHidden { showBoth() } }

    private func showBoth() {
        let position = lastPosition ?? floor(bounds.width * 0.55)
        setPosition(max(Self.minBoard, min(position, bounds.width - Self.minNotes)), ofDividerAt: 0)
        panesMayHaveChanged()
    }

    private func panesMayHaveChanged() {
        let now = (board: boardHidden, notes: notesHidden)
        if !now.board && !now.notes { lastPosition = board.frame.maxX }
        guard now != hiddenPanes else { return }
        hiddenPanes = now
        board.showsSeparator = !now.notes
        notes.showsBoardGlow = now.board
        window?.invalidateCursorRects(for: self)
        onPanesChanged?()
    }

    // MARK: - Delegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        Self.minBoard
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        bounds.width - Self.minNotes
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { true }

    func splitView(_ splitView: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                   ofDividerAt i: Int) -> NSRect {
        if boardHidden { return NSRect(x: 0, y: 0, width: Self.edgeGrip, height: bounds.height) }
        if notesHidden { return NSRect(x: bounds.maxX - Self.edgeGrip, y: 0, width: Self.edgeGrip, height: bounds.height) }
        return drawn.insetBy(dx: -5, dy: 0)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) { panesMayHaveChanged() }

    // MARK: - Dragging a hidden side back in

    // AppKit doesn't start a drag from a collapsed divider at the window edge, so track that one here.
    // The grip lies on the visible side's empty margin.
    private func inEdgeGrip(_ p: NSPoint) -> Bool {
        (boardHidden && p.x >= 0 && p.x < Self.edgeGrip)
            || (notesHidden && p.x < bounds.maxX && p.x >= bounds.maxX - Self.edgeGrip)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        inEdgeGrip(convert(point, from: superview)) ? self : super.hitTest(point)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window, inEdgeGrip(convert(event.locationInWindow, from: nil)) else { super.mouseDown(with: event); return }
        let fromLeft = boardHidden
        var dragged = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            dragged = true
            let x = convert(next.locationInWindow, from: nil).x
            // Same feel as hiding: the side appears once it's dragged past half its minimum width.
            let show = fromLeft ? x > Self.minBoard / 2 : bounds.width - x > Self.minNotes / 2
            let visible = max(Self.minBoard, min(x, bounds.width - Self.minNotes))
            setPosition(show ? visible : (fromLeft ? 0 : bounds.width), ofDividerAt: 0)
        }
        if !dragged { showBoth() } // a plain click opens it too
        panesMayHaveChanged()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard boardHidden || notesHidden else { return }
        addCursorRect(NSRect(x: boardHidden ? 0 : bounds.maxX - Self.edgeGrip, y: 0, width: Self.edgeGrip, height: bounds.height),
                      cursor: .resizeLeftRight)
    }
}

/// Glowing line in the margin left of the notes while the board is hidden: the board is there, pull it out.
/// Clicks and drags on it go to `MainSplitView`.
final class BoardGlow: NSView {
    private let line = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(line)
        line.cornerRadius = 1.5
        line.locations = [0, 0.15, 0.85, 1] // fades out at both ends
        line.shadowOffset = .zero
        line.shadowRadius = 5
        line.shadowOpacity = 1
        setBright(false)
        toolTip = "Show the board"
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    // Also called when the appearance or the accent color changes.
    override func updateLayer() {
        let color = NSColor.controlAccentColor
        line.colors = [0, 1, 1, 0].map { color.withAlphaComponent($0).cgColor }
        line.shadowColor = color.cgColor
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = NSRect(x: 5, y: 0, width: 3, height: bounds.height)
        CATransaction.commit()
    }

    private func setBright(_ bright: Bool) { line.opacity = bright ? 1 : 0.8 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setBright(true) }
    override func mouseExited(with event: NSEvent) { setBright(false) }
}
