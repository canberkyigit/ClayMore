import AppKit

/// Checklist lines in notes and task descriptions: "- [ ] milk", "1. [x] bread", or just "[ ] eggs".
/// They stay plain text; a click on the box writes or removes the x.
enum Checklist {
    struct Item {
        /// "[ ]" or "[x]".
        let box: NSRange
        /// From the box to the end of its line.
        let line: NSRange
        /// What comes after the box, without the space between them.
        let text: NSRange
        let done: Bool
    }

    // What follows the box keeps Markdown links, "[x](…)", out.
    private static let pattern = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-*•][ \t]*|\d{1,3}[.)][ \t]+)?(\[([ xX])\])(?=[ \t]|$)[ \t]*(.*)$"#, options: .anchorsMatchLines)

    static func items(in text: String, range: NSRange? = nil) -> [Item] {
        guard text.contains("[ ]") || text.contains("[x]") || text.contains("[X]") else { return [] }
        let ns = text as NSString
        return pattern.matches(in: text, range: range ?? NSRange(location: 0, length: ns.length)).map { match in
            let box = match.range(at: 1)
            return Item(box: box, line: NSRange(location: box.location, length: NSMaxRange(match.range) - box.location), text: match.range(at: 3),
                        done: ns.substring(with: match.range(at: 2)) != " ")
        }
    }

    /// How many boxes are ticked; nil if there are none at all.
    static func progress(in text: String) -> (done: Int, total: Int)? {
        let items = items(in: text)
        return items.isEmpty ? nil : (items.filter(\.done).count, items.count)
    }
}

extension NSAttributedString.Key {
    /// Marks what `styleChecklists` styled, so it can be undone when the line changes.
    static let claymoreChecklist = NSAttributedString.Key("ClayMoreChecklist")
}
