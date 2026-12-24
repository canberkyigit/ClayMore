import AppKit

/// Drags the divider with real mouse events: to each edge, and back in from it.
private func dragDivider(in window: NSWindow) {
    let split = window.contentView!.subviews.compactMap { $0 as? MainSplitView }.first!
    let width = split.bounds.width
    func drag(from: CGFloat, to: CGFloat, then: @escaping () -> Void) {
        let path = [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, (from + to) / 2), (.leftMouseDragged, to), (.leftMouseUp, to)]
        for (type, x) in path where from != to || type != .leftMouseDragged { // no distance: a plain click
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 300), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: then)
    }
    let start = split.subviews[0].frame.maxX
    let purple = split.dividerGlow
    check("a purple line marks the divider with both open", !purple.isHidden && abs(purple.frame.midX - start - 0.5) < 1.5
          && purple.frame.height == split.bounds.height - Theme.topInset - 12, purple.frame)
    drag(from: start, to: 3) {
        check("dragging to the left edge leaves only notes", split.boardHidden && !split.notesHidden
              && split.subviews[1].frame.width >= width - 1, split.subviews.map(\.frame))
        let glow = split.subviews[1].subviews.compactMap { $0 as? EdgeGlow }.first
        let redGlow = split.subviews[0].subviews.compactMap { $0 as? EdgeGlow }.first
        check("a glowing line marks the hidden board", glow?.isHidden == false)
        check("the purple one is off then", purple.isHidden)
        let again = MainSplitView(frame: split.frame, board: BoardView(frame: .zero), notes: NotesView(frame: .zero))
        check("the hidden side is remembered", again.boardHidden && !again.notesHidden, again.subviews.map(\.frame))
        // The gap between the note list and the editor: nothing there, so nothing may happen.
        let gap = split.subviews[1].frame.minX + 12 + 176 + 5
        drag(from: gap, to: gap) {
        check("a click between the note list and the editor does nothing", split.boardHidden, split.subviews.map(\.frame))
        drag(from: gap, to: gap + 400) {
        check("nor does a drag there", split.boardHidden, split.subviews.map(\.frame))
        drag(from: 8, to: 600) {
            check("dragging in from the left brings the board back", !split.boardHidden
                  && abs(split.subviews[0].frame.width - 600) < 12, split.subviews.map(\.frame))
            check("the line goes away with the board back", glow?.isHidden == true)
            check("and the purple one is on the divider again", !purple.isHidden && abs(purple.frame.midX - split.subviews[0].frame.maxX - 0.5) < 1.5, purple.frame)
            let between = split.subviews[0].subviews[0].frame.maxX + 5, before = split.subviews[0].frame.width
            drag(from: between, to: between + 200) {
            check("dragging between two columns leaves the divider alone", split.subviews[0].frame.width == before, split.subviews.map(\.frame))
            drag(from: split.subviews[0].frame.maxX, to: width - 3) {
                check("dragging to the right edge leaves only the board", split.notesHidden && !split.boardHidden
                      && split.subviews[0].frame.width >= width - 1, split.subviews.map(\.frame))
                check("a red line marks the hidden notes, the blue one is off", redGlow?.isHidden == false && glow?.isHidden == true && purple.isHidden)
                check("typing can't reach the hidden notes", !(window.firstResponder is EditorTextView))
                drag(from: width - 8, to: width - 500) {
                    check("the red line goes away with the notes back", redGlow?.isHidden == true)
                    check("dragging in from the right brings the notes back", !split.notesHidden && !split.boardHidden,
                          split.subviews.map(\.frame))
                    split.setPosition(0, ofDividerAt: 0)
                    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 6, y: 300), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(up, atStart: false)
                    split.mouseDown(with: up)
                    check("a click on the line starts showing the board", !split.boardHidden && split.subviews[0].frame.width < 100,
                          split.subviews.map(\.frame))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        let width = split.subviews[0].frame.width
                        check("it glides in", width > 20 && width < 760, width)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        check("it settles where it was", abs(split.subviews[0].frame.width - 780) < 12, split.subviews.map(\.frame))
                        split.setPosition(0, ofDividerAt: 0)
                        (NSApp.delegate as? AppDelegate)?.newTask(nil)
                        check("New Task can be typed while the board slides in",
                              (window.firstResponder as? NSTextView)?.isDescendant(of: split.subviews[0]) == true, window.firstResponder as Any)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            check("New Task shows the hidden board", !split.boardHidden && split.subviews[0].frame.width >= 480,
                                  split.subviews.map(\.frame))
                            exit(failures == 0 ? 0 : 1)
                        }
                    }
                }
            }
            }
        }
        }
        }
    }
}

/// Launches the real app (window and all) and clicks the search box through AppKit's own event routing,
/// which handles the title bar strip specially. The window shows briefly and takes focus.
func clickTests() {
    let delegate = AppDelegate()
    NSApp.setActivationPolicy(.regular) // a frontmost app with a key window, as when you click it
    NSApp.delegate = delegate

    func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        withExtendedLifetime(delegate) {}
        let window = NSApp.windows.first { $0.title == "ClayMore" }!
        let box = window.contentView!.subviews.compactMap { $0 as? SearchBox }.first!
        let searching = { (window.firstResponder as? NSTextView)?.delegate === box.field }
        let frame = box.convert(box.bounds, to: nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        check("launch puts the cursor in the note, not search", !searching())
        check("the search box is just the magnifier", box.field.placeholderString ?? "" == "" && box.field.placeholderAttributedString?.string ?? "" == ""
              && box.field.accessibilityLabel() == "Search")

        // Posted clicks are only dequeued by NSApp's own event loop, so each step returns to it
        // (pump() would spin a nested run loop that leaves them queued).
        click(window, at: NSPoint(x: frame.midX, y: frame.midY))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            check("a click in the title bar strip focuses search", searching())
            window.makeFirstResponder(nil)
            click(window, at: NSPoint(x: frame.minX + 14, y: frame.midY)) // on the magnifier
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                check("a click on the icon focuses search too", searching())

                // Window coordinates run bottom-up: compare the gap above the box with the gap down to the panels.
                let content = window.contentView!.bounds.height
                check("the box sits midway between the window top and the panels",
                      abs((content - frame.maxY) - (frame.minY - (content - Theme.topInset))) < 1,
                      (content - frame.maxY, frame.minY - (content - Theme.topInset)))
                dragDivider(in: window)
            }
        }
    }
    NSApp.run()
}
