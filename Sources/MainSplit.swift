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
    /// On the divider while both sides are open. A layer, as a split view takes any subview for another side.
    let dividerGlow = GlowLine()

    private static let minBoard: CGFloat = 480
    private static let minNotes: CGFloat = 420 // note list + a usable editor
    /// Grab area along the window edge while a side is hidden: the panels' outer margin.
    private static let edgeGrip: CGFloat = 12
    /// How far to either side of the visible divider it can be grabbed.
    private static let dividerReach: CGFloat = 5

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
        wantsLayer = true
        dividerGlow.zPosition = 1 // over both sides
        layer?.addSublayer(dividerGlow)
        viewDidChangeEffectiveAppearance()
        panesMayHaveChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Layer-backed split views draw the divider themselves (drawDivider isn't called), so keep it
    // invisible: `dividerGlow` shows where it is, limited to the panels' height.
    override var dividerColor: NSColor { .clear }

    func showBoard() { if boardHidden { showBoth() } }
    func showNotes() { if notesHidden { showBoth() } }

    private func showBoth() {
        let position = lastPosition ?? floor(bounds.width * 0.55)
        slide(to: max(Self.minBoard, min(position, bounds.width - Self.minNotes)), fromRest: true)
    }

    private func placeDividerGlow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dividerGlow.isHidden = boardHidden || notesHidden
        dividerGlow.frame = NSRect(x: board.frame.maxX + (dividerThickness - GlowLine.width) / 2, y: Theme.topInset,
                                   width: GlowLine.width, height: max(0, bounds.height - Theme.topInset - 12))
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { dividerGlow.setColor(.systemPurple) }
    }

    private func panesMayHaveChanged() {
        placeDividerGlow()
        let now = (board: boardHidden, notes: notesHidden)
        if !now.board && !now.notes && !sliding { lastPosition = board.frame.maxX }
        guard now != hiddenPanes else { return }
        hiddenPanes = now
        board.showsNotesGlow = now.notes
        notes.showsBoardGlow = now.board
        window?.invalidateCursorRects(for: self)
        onPanesChanged?()
    }

    // MARK: - Delegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        sliding ? 0 : Self.minBoard
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        sliding ? bounds.width : bounds.width - Self.minNotes
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { true }

    func splitView(_ splitView: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                   ofDividerAt i: Int) -> NSRect {
        if boardHidden { return NSRect(x: 0, y: 0, width: Self.edgeGrip, height: bounds.height) }
        if notesHidden { return NSRect(x: bounds.maxX - Self.edgeGrip, y: 0, width: Self.edgeGrip, height: bounds.height) }
        return drawn.insetBy(dx: -Self.dividerReach, dy: 0)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) { panesMayHaveChanged() }

    // MARK: - Dragging

    // NSSplitView snaps a side open or shut halfway, and won't start a drag from a collapsed divider at all.
    // So drags are tracked here: the divider follows the mouse all the way, and glides into place when let go.

    /// The divider is on the move, so it may be anywhere, not just where both sides fit.
    private var sliding = false
    private var slideTimer: Timer?

    private var dividerPosition: CGFloat { boardHidden ? 0 : notesHidden ? bounds.width : board.frame.width }

    /// While it moves, a side that gets too narrow keeps this layout and slides under the window edge.
    private func beginSliding(boardWidth: CGFloat, notesWidth: CGFloat) {
        slideTimer?.invalidate()
        slideTimer = nil
        sliding = true
        board.slideWidth = boardWidth
        notes.slideWidth = notesWidth
    }

    private func endSliding(at position: CGFloat) {
        slideTimer?.invalidate()
        slideTimer = nil
        sliding = false
        board.slideWidth = nil
        notes.slideWidth = nil
        setPosition(position, ofDividerAt: 0) // hides the side for real at either end
        panesMayHaveChanged()
    }

    /// Glides the divider to `target`, picking up speed first if it starts from rest rather than from a drag.
    private func slide(to target: CGFloat, fromRest: Bool = false) {
        let start = dividerPosition
        // A side that's opening is laid out at its final width from the start: it slides in, nothing reflows.
        beginSliding(boardWidth: max(Self.minBoard, min(target, board.slideWidth ?? target)),
                     notesWidth: max(Self.minNotes, bounds.width - target))
        guard abs(target - start) > 1, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            endSliding(at: target)
            return
        }
        // Take the first step now, so what's being shown can already take the keyboard focus.
        setPosition(start + (target > start ? 1 : -1), ofDividerAt: 0)
        let began = CACurrentMediaTime(), duration = fromRest ? 0.36 : 0.28
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = min(1, (CACurrentMediaTime() - began) / duration)
            if t == 1 { endSliding(at: target); return }
            let eased = fromRest ? t * t * (3 - 2 * t) : 1 - pow(1 - t, 3)
            setPosition((start + (target - start) * eased).rounded(), ofDividerAt: 0)
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    // While a side is hidden, the grip lies on the visible side's empty margin.
    private func inEdgeGrip(_ p: NSPoint) -> Bool {
        (boardHidden && p.x >= 0 && p.x < Self.edgeGrip)
            || (notesHidden && p.x < bounds.maxX && p.x >= bounds.maxX - Self.edgeGrip)
    }

    private func onDivider(_ p: NSPoint) -> Bool {
        if boardHidden || notesHidden { return inEdgeGrip(p) }
        return abs(p.x - (board.frame.maxX + dividerThickness / 2)) <= Self.dividerReach + dividerThickness / 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        inEdgeGrip(convert(point, from: superview)) ? self : super.hitTest(point)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        // Clicks on empty space in either side end up here too; only the divider itself counts.
        guard let window, onDivider(convert(event.locationInWindow, from: nil)) else { return }
        let wasHidden = boardHidden || notesHidden
        let start = dividerPosition, mouseStart = convert(event.locationInWindow, from: nil).x
        var position = start, dragged = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            if !dragged {
                dragged = true
                beginSliding(boardWidth: Self.minBoard, notesWidth: Self.minNotes)
            }
            position = max(0, min(start + convert(next.locationInWindow, from: nil).x - mouseStart, bounds.width))
            setPosition(position, ofDividerAt: 0)
        }
        guard dragged else {
            if wasHidden { showBoth() } // a plain click opens it too
            return
        }
        // Let go: a side that's less than half in goes away, otherwise it gets at least its minimum width.
        let maxPosition = bounds.width - Self.minNotes
        if position < Self.minBoard / 2 {
            slide(to: 0)
        } else if position > bounds.width - Self.minNotes / 2 {
            slide(to: bounds.width)
        } else {
            slide(to: max(Self.minBoard, min(position, maxPosition)))
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard boardHidden || notesHidden else { return }
        addCursorRect(NSRect(x: boardHidden ? 0 : bounds.maxX - Self.edgeGrip, y: 0, width: Self.edgeGrip, height: bounds.height),
                      cursor: .resizeLeftRight)
    }
}

/// A thin line of light, fading out at both ends.
final class GlowLine: CAGradientLayer {
    static let width: CGFloat = 3

    override init() {
        super.init()
        cornerRadius = 1.5
        locations = [0, 0.15, 0.85, 1]
        shadowOffset = .zero
        shadowRadius = 5
        shadowOpacity = 1
        opacity = 0.8
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// Layers don't follow the appearance by themselves: call this again when it changes.
    func setColor(_ color: NSColor) {
        colors = [0, 1, 1, 0].map { color.withAlphaComponent($0).cgColor }
        shadowColor = color.cgColor
    }
}

/// Glowing line in the margin on the side where something is hidden: it's there, pull it out.
/// Its color tells the modes apart: blue on the left for just notes, red on the right for just the board
/// (and purple between them for both, which is `MainSplitView`'s own).
/// Clicks and drags on it go to `MainSplitView`.
final class EdgeGlow: NSView {
    private let line = GlowLine()
    private let color: NSColor

    init(color: NSColor, toolTip: String) {
        self.color = color
        super.init(frame: .zero)
        self.toolTip = toolTip
        isHidden = true
        wantsLayer = true
        layer?.addSublayer(line)
        setBright(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    // Also called when the appearance or the accent color changes.
    override func updateLayer() {
        line.setColor(color)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = NSRect(x: (bounds.width - GlowLine.width) / 2, y: 0, width: GlowLine.width, height: bounds.height)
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
