import AppKit

/// The live filter typed into the search field at the top of the window.
/// Matching ignores case and accents ("cafe" finds "Café", "isik" finds "Işık"); every word must appear.
enum Search {
    private(set) static var terms: [String] = []

    static var isActive: Bool { !terms.isEmpty }

    static func set(_ query: String) {
        terms = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func fold(_ s: String) -> String {
        // Folding leaves the dotless "ı" alone, so map it by hand.
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "ı", with: "i")
    }

    /// `folded` must already have gone through `fold`.
    static func matches(folded: String, terms: [String] = terms) -> Bool {
        terms.allSatisfy { folded.contains($0) }
    }

    static func matches(_ parts: String...) -> Bool {
        matches(folded: fold(parts.joined(separator: "\n")))
    }

    // MARK: - Where it matches

    /// Text that `range` can look for terms in, with every character where it was.
    static func searchable(_ text: String) -> NSString {
        // Foundation's own string: looking through a bridged Swift one is many times slower.
        let copy = NSMutableString(string: text)
        copy.replaceOccurrences(of: "ı", with: "i", options: .literal, range: NSRange(location: 0, length: copy.length))
        return copy
    }

    static func range(of term: String, in text: NSString, within range: NSRange? = nil) -> NSRange {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: range ?? NSRange(location: 0, length: text.length))
    }

    /// The line below the title with the most search words in it, starting shortly before the first of them.
    /// If only the title has them, the first line below it. Empty if there's nothing below the title.
    static func excerpt(of text: String, terms: [String] = terms) -> String {
        let ns = searchable(text), original = NSString(string: text)
        let visible = CharacterSet.whitespacesAndNewlines.inverted
        let title = ns.rangeOfCharacter(from: visible)
        guard title.location != NSNotFound else { return "" }
        let start = NSMaxRange(ns.lineRange(for: title))
        let body = NSRange(location: start, length: ns.length - start)

        /// Not all of a line that's a whole page long.
        func line(around range: NSRange) -> NSRange {
            let line = ns.lineRange(for: range), from = max(line.location, range.location - 200)
            return NSRange(location: from, length: min(NSMaxRange(line), NSMaxRange(range) + 200) - from)
        }
        var best: (line: NSRange, match: Int, words: Int)?
        for term in terms {
            let match = range(of: term, in: ns, within: body)
            guard match.location != NSNotFound else { continue }
            let line = line(around: match)
            let found = terms.map { range(of: $0, in: ns, within: line).location }.filter { $0 != NSNotFound }
            let first = found.min() ?? match.location
            if best.map({ found.count > $0.words || (found.count == $0.words && line.location < $0.line.location) }) ?? true {
                best = (line, first, found.count)
            }
        }
        if best == nil {
            let next = ns.rangeOfCharacter(from: visible, range: body)
            guard next.location != NSNotFound else { return "" }
            best = (line(around: next), next.location, 0)
        }
        guard let best else { return "" }

        let first = ns.rangeOfCharacter(from: visible, range: best.line).location
        var from = first, cut = false
        if best.match - first > 14 {
            // From the start of a word, if there's one just before the match.
            let near = NSRange(location: best.match - 12, length: 12)
            let space = ns.rangeOfCharacter(from: .whitespaces, range: near)
            from = space.location == NSNotFound ? ns.rangeOfComposedCharacterSequence(at: near.location).location : NSMaxRange(space)
            cut = true
        }
        let end = min(NSMaxRange(best.line), from + 200)
        let part = original.substring(with: original.rangeOfComposedCharacterSequences(for: NSRange(location: from, length: end - from)))
        return (cut ? "…" : "") + part.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\t", with: " ")
    }

    /// One line of text with the search words marked.
    static func marked(_ line: String, terms: [String] = terms, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let out = NSMutableAttributedString(string: line, attributes: attributes)
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
        let ns = searchable(line)
        for term in terms {
            var from = 0
            while from < ns.length {
                let match = range(of: term, in: ns, within: NSRange(location: from, length: ns.length - from))
                guard match.location != NSNotFound, match.length > 0 else { break }
                out.addAttributes([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35), .foregroundColor: NSColor.labelColor], range: match)
                from = NSMaxRange(match)
            }
        }
        return out
    }
}
