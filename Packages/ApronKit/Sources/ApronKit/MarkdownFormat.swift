import Foundation

/// A draft's text and selection, as a formatting change reads and returns them, as apron-web's
/// `TextEdit`. Positions are UTF-16 offsets, as the web's and as a `UITextView` counts them.
public struct TextEdit: Hashable, Sendable {
    public var text: String
    /// The selection, `start` ≤ `end`; equal for a bare caret.
    public var start: Int
    public var end: Int

    public init(text: String, start: Int, end: Int) {
        self.text = text
        self.start = start
        self.end = end
    }

    public init(text: String, caret: Int) {
        self.init(text: text, start: caret, end: caret)
    }

    public var isCaret: Bool { start == end }
}

/// The text as UTF-16, sliced and searched the way JavaScript's strings are.
private struct U16 {
    let ns: NSString
    init(_ text: String) { ns = text as NSString }

    var count: Int { ns.length }
    func slice(_ from: Int, _ to: Int? = nil) -> String {
        let end = min(to ?? ns.length, ns.length), start = min(max(0, from), end)
        return ns.substring(with: NSRange(location: start, length: end - start))
    }
    func char(_ at: Int) -> String? { at >= 0 && at < ns.length ? ns.substring(with: NSRange(location: at, length: 1)) : nil }
    func indexOf(_ needle: String, from: Int) -> Int {
        guard from <= ns.length else { return -1 }
        let found = ns.range(of: needle, range: NSRange(location: max(0, from), length: ns.length - max(0, from)))
        return found.location == NSNotFound ? -1 : found.location
    }
    /// `lastIndexOf(needle, before)`: the last at or before `before`.
    func lastIndexOf(_ needle: String, before: Int) -> Int {
        // As JavaScript's, a negative position looks at the start.
        let before = max(0, before)
        let end = min(ns.length, before + needle.utf16.count)
        let found = ns.range(of: needle, options: .backwards, range: NSRange(location: 0, length: end))
        return found.location == NSNotFound ? -1 : found.location
    }
}

private func regex(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern)
}

private extension NSRegularExpression {
    /// The groups of the first match in `text` (nil for a group that took no part), or nil.
    func groups(_ text: String) -> [String?]? {
        let ns = text as NSString
        guard let match = firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0 ..< match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? nil : ns.substring(with: match.range(at: $0)) }
    }
    func test(_ text: String) -> Bool { groups(text) != nil }
}

/// The full-panel composer's formatting (apron-web's `markdown-format.ts`, #229, #243): each a
/// pure change to the draft's text and selection that turns its format off again when pressed a
/// second time.
public enum MarkdownFormat {
    public enum LinePrefix: Sendable { case quote, bullet, number, task }

    private static func lineStart(_ text: U16, _ at: Int) -> Int { at <= 0 ? 0 : text.lastIndexOf("\n", before: at - 1) + 1 }
    private static func lineEnd(_ text: U16, _ at: Int) -> Int {
        let end = text.indexOf("\n", from: at)
        return end < 0 ? text.count : end
    }

    /// The whole lines a selection touches. A selection ending right after a line break leaves
    /// the next line alone.
    private static func touchedLines(_ edit: TextEdit, _ text: U16) -> (from: Int, to: Int) {
        let last = edit.end > edit.start && text.char(edit.end - 1) == "\n" ? edit.end - 1 : edit.end
        return (lineStart(text, edit.start), lineEnd(text, max(edit.start, last)))
    }

    /// How many of `char` run back from `at` (`back`) or on from it.
    private static func run(_ text: U16, _ at: Int, _ char: String, back: Bool) -> Int {
        var count = 0
        if back {
            while at - count > 0, text.char(at - count - 1) == char { count += 1 }
        } else {
            while at + count < text.count, text.char(at + count) == char { count += 1 }
        }
        return count
    }

    /// Bold (`**`), italic (`*`), strikethrough (`~~`) or inline code (`` ` ``) around the
    /// selection, leaving out the spaces at its ends; off again when the selection already has
    /// it, inside or just outside. A marker is there when the run of its character holds it, so
    /// italic and bold each come off `***both***` alone. A bare caret gets the pair around it.
    public static func wrap(_ edit: TextEdit, _ marker: String) -> TextEdit {
        let text = U16(edit.text)
        var start = edit.start, end = edit.end
        while start < end, text.char(start)?.first?.isWhitespace == true { start += 1 }
        while end > start, text.char(end - 1)?.first?.isWhitespace == true { end -= 1 }
        let size = marker.utf16.count
        let char = String(marker.prefix(1))
        // A run of 1 holds `*`, of 2 `**`, of 3 both: the run's length has the marker's length as one of its bits.
        let holds = { (count: Int) in count & size != 0 }
        if holds(run(text, start, char, back: true)), holds(run(text, end, char, back: false)) {
            return TextEdit(text: text.slice(0, start - size) + text.slice(start, end) + text.slice(end + size), start: start - size, end: end - size)
        }
        let inner = U16(text.slice(start, end))
        if inner.count >= 2 * size, holds(run(inner, 0, char, back: false)), holds(run(inner, inner.count, char, back: true)) {
            return TextEdit(text: text.slice(0, start) + inner.slice(size, inner.count - size) + text.slice(end), start: start, end: end - 2 * size)
        }
        return TextEdit(text: text.slice(0, start) + marker + inner.slice(0) + marker + text.slice(end), start: start + size, end: end + size)
    }

    private static let linkTail = regex(#"^\]\([^)\s]*\)"#)
    private static let linkHead = regex(#"\[([^\]\n]*)\]\($"#)
    private static let urlStop = regex(#"[)\s]"#)

    /// A link: `[selection](url)`, with `url` selected to type over; with nothing selected, the
    /// label is `link`. Off again with its label or its URL selected: the link gives way to its label.
    public static func link(_ edit: TextEdit) -> TextEdit {
        let text = U16(edit.text)
        let start = edit.start, end = edit.end
        if text.char(start - 1) == "[", let tail = linkTail.groups(text.slice(end))?[0] {
            return TextEdit(text: text.slice(0, start - 1) + text.slice(start, end) + text.slice(end + tail.utf16.count), start: start - 1, end: end - 1)
        }
        if let head = linkHead.groups(text.slice(0, start)), let whole = head[0], let label = head[1],
           text.char(end) == ")", !urlStop.test(text.slice(start, end)) {
            let from = start - whole.utf16.count
            return TextEdit(text: text.slice(0, from) + label + text.slice(end + 1), start: from, end: from + label.utf16.count)
        }
        let selected = text.slice(start, end)
        let before = text.slice(0, start) + "[" + (selected.isEmpty ? "link" : selected) + "]("
        let at = before.utf16.count
        return TextEdit(text: before + "url)" + text.slice(end), start: at, end: at + 3)
    }

    private static let prefixes: [LinePrefix: NSRegularExpression] = [
        .quote: regex("^> ?"),
        .bullet: regex(#"^[-*+] (?!\[[ xX]\] )"#),
        .number: regex(#"^\d+[.)] "#),
        .task: regex(#"^[-*+] \[[ xX]\] "#),
    ]
    /// A list item's prefix, a task's with its box, which the other kind of list replaces.
    private static let listItem = regex(#"^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )"#)

    private static func replacingFirst(_ pattern: NSRegularExpression, in line: String) -> String {
        pattern.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
    }

    /// A quote or list for every line the selection touches; off again when every one of them
    /// but blank lines has it. A quote takes in the blank lines between, as `>`; a list leaves
    /// them out. The other kind of list gives way, numbers count from 1. The lines stay selected;
    /// a bare caret keeps its place in its line, and on an empty line starts the list there.
    public static func prefixLines(_ edit: TextEdit, _ kind: LinePrefix) -> TextEdit {
        let text = U16(edit.text)
        let (from, to) = touchedLines(edit, text)
        let lines = text.slice(from, to).components(separatedBy: "\n")
        let prefix = prefixes[kind]!
        let blank = { (line: String) in line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let off = lines.contains { prefix.test($0) } && lines.allSatisfy { prefix.test($0) || blank($0) }
        var count = 0
        let starting = edit.isCaret && lines.count == 1
        let out = lines.map { line -> String in
            if off { return replacingFirst(prefix, in: line) }
            if kind == .quote { return line.isEmpty ? ">" : "> " + line }
            if blank(line), !starting { return line }
            let marker: String
            switch kind {
            case .bullet: marker = "- "
            case .task: marker = "- [ ] "
            default:
                count += 1
                marker = "\(count). "
            }
            return marker + replacingFirst(listItem, in: line)
        }
        let joined = out.joined(separator: "\n")
        let result = text.slice(0, from) + joined + text.slice(to)
        guard edit.isCaret else { return TextEdit(text: result, start: from, end: from + joined.utf16.count) }
        // A bare caret is on one line: it keeps its place in that line's text, after the prefix.
        let before = Array(lines[0].utf16), after = Array(out[0].utf16)
        var body = 0
        while body < before.count, body < after.count, before[before.count - 1 - body] == after[after.count - 1 - body] { body += 1 }
        let oldPrefix = before.count - body, newPrefix = after.count - body
        let caret = from + max(newPrefix, edit.start - from - oldPrefix + newPrefix)
        return TextEdit(text: result, caret: caret)
    }

    /// A fenced code block around the lines the selection touches, them selected inside it; an
    /// empty one at a bare caret's line. Off again with the lines inside a block selected, or the
    /// block with its fences.
    public static func codeBlock(_ edit: TextEdit) -> TextEdit {
        let text = U16(edit.text)
        let (from, to) = touchedLines(edit, text)
        let lines = text.slice(from, to).components(separatedBy: "\n")
        if lines.count >= 2, lines[0].hasPrefix("```"), lines[lines.count - 1] == "```" {
            let body = lines.dropFirst().dropLast().joined(separator: "\n")
            return TextEdit(text: text.slice(0, from) + body + text.slice(to), start: from, end: from + body.utf16.count)
        }
        if from > 0, text.char(to) == "\n" {
            let opens = lineStart(text, from - 1)
            let closes = lineEnd(text, to + 1)
            if text.slice(opens, from - 1).hasPrefix("```"), text.slice(to + 1, closes) == "```" {
                let body = text.slice(from, to)
                return TextEdit(text: text.slice(0, opens) + body + text.slice(closes), start: opens, end: opens + body.utf16.count)
            }
        }
        let body = text.slice(from, to)
        let open = "```\n"
        return TextEdit(text: text.slice(0, from) + open + body + "\n```" + text.slice(to),
                        start: from + open.utf16.count, end: from + open.utf16.count + body.utf16.count)
    }
}

/// Lists that carry on as they are typed (apron-web's `list-continue.ts`, #243).
public enum ListContinue {
    private static let item = regex(#"^([ \t]*(?:>[ \t]?)*[ \t]*)(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?"#)
    private static let taskShorthand = regex(#"^([ \t]*(?:>[ \t]?)*[ \t]*)(?:[-*+][ \t]?)?\[ ?\] $"#)
    private static let fence = regex(#"^[ \t]*(?:>[ \t]?)*[ \t]*(?:```|~~~)"#)

    /// Whether the line starting at `from` is inside a fenced code block, counting the fences
    /// on the lines before it (apron-web's `fencedAt`).
    public static func fenced(_ text: String, at from: Int) -> Bool {
        let text = U16(text)
        var fenced = false
        var at = 0
        while at < from {
            let end = text.indexOf("\n", from: at)
            if fence.test(text.slice(at, end < 0 ? text.count : end)) { fenced.toggle() }
            if end < 0 { break }
            at = end + 1
        }
        return fenced
    }

    /// A new line typed at the caret on a list item carries the list on: the same marker after
    /// the same indentation and quotes, a number one up, a task unticked. On an item with nothing
    /// in it yet the list ends instead, with a blank line after it. Nil for a plain line break:
    /// a selection, a line that isn't a list item, a caret inside the marker, or a code block.
    public static func continueList(_ edit: TextEdit) -> TextEdit? {
        guard edit.isCaret else { return nil }
        let text = U16(edit.text)
        let start = edit.start
        let from = text.lastIndexOf("\n", before: start - 1) + 1
        let lineEnd = text.indexOf("\n", from: start)
        let line = text.slice(from, lineEnd < 0 ? text.count : lineEnd)
        guard let groups = item.groups(line), let marker = groups[0], start - from >= marker.utf16.count,
              !fenced(edit.text, at: from) else { return nil }
        let opens = groups[1] ?? "", space = groups[5] ?? ""
        if U16(line).slice(marker.utf16.count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Nothing in it: the list ends here, a blank line (in its quote) setting it apart.
            let quote = opens.filter { $0 != " " && $0 != "\t" }
            let ended = quote + "\n" + (quote.isEmpty ? "" : quote + " ")
            let after = from + ended.utf16.count
            return TextEdit(text: text.slice(0, from) + ended + text.slice(from + line.utf16.count), caret: after)
        }
        let bullet = groups[2] ?? "\((Int(groups[3] ?? "") ?? 0) + 1)\(groups[4] ?? "")"
        let next = opens + bullet + space + (groups[6] == nil ? "" : "[ ] ")
        return TextEdit(text: text.slice(0, start) + "\n" + next + text.slice(start), caret: start + 1 + next.utf16.count)
    }

    /// A checklist item typed short at a line's start (`[]`, `[ ]`, `-[]`, `- []`, `-[ ]`, then a
    /// space), written out as `- [ ] ` with the caret after it. Nil anywhere else.
    public static func expandTask(_ edit: TextEdit) -> TextEdit? {
        let text = U16(edit.text)
        let start = edit.start
        guard edit.isCaret, text.char(start - 1) == " ", text.char(start - 2) == "]" else { return nil }
        let from = text.lastIndexOf("\n", before: start - 1) + 1
        let typed = text.slice(from, start)
        guard let groups = taskShorthand.groups(typed), !fenced(edit.text, at: from) else { return nil }
        let written = (groups[1] ?? "") + "- [ ] "
        guard written != typed else { return nil }
        return TextEdit(text: text.slice(0, from) + written + text.slice(start), caret: from + written.utf16.count)
    }

    /// What one keystroke from `old` to `new` should become: a line break typed at a list item
    /// carries the list on, a space after a short checkbox writes it out. Nil where neither, so
    /// the field keeps what was typed; the result is never itself one character more than `old`.
    public static func typed(from old: String, to new: String) -> TextEdit? {
        let a = Array(old.utf16), b = Array(new.utf16)
        guard b.count == a.count + 1 else { return nil }
        var at = 0
        while at < a.count, a[at] == b[at] { at += 1 }
        guard Array(b[(at + 1)...]) == Array(a[at...]) else { return nil }
        switch b[at] {
        case 0x0A: return continueList(TextEdit(text: old, caret: at))
        case 0x20: return expandTask(TextEdit(text: new, caret: at + 1))
        default: return nil
        }
    }
}
