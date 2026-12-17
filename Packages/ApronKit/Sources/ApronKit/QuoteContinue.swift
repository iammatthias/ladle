import Foundation

/// Typing in a quote, as apron-web's composer does (#369): a new line on a quoted line carries the
/// quote on, or ends one level of it on an empty line, and lines pasted on a quoted line are quoted
/// too, so all of them stay in the quote.
public enum QuoteContinue {
    /// Text and where the caret goes in it.
    public struct Change: Equatable, Sendable {
        public var text: String
        public var caret: String.Index
    }

    /// The change typing made to `old` to give `new`, quoted where it was typed on a quoted line:
    /// a single new line is `continueQuote`'s, anything longer with a line break in it a paste
    /// (`quotePasted`). Nil for any other change, which stays as typed. The composer's field gives
    /// its text, not the keys pressed, so the change is read from the two.
    public static func typed(from old: String, to new: String) -> Change? {
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let oldRest = old.dropFirst(prefix), newRest = new.dropFirst(prefix)
        let suffix = zip(oldRest.reversed(), newRest.reversed()).prefix { $0 == $1 }.count
        guard oldRest.count == suffix else { return nil }
        let inserted = String(newRest.dropLast(suffix))
        let at = old.index(old.startIndex, offsetBy: prefix)
        if inserted == "\n" { return continueQuote(old, at: at) }
        guard inserted.count > 1, inserted.contains(where: \.isNewline), let quoted = quotePasted(old, at: at, pasted: inserted) else { return nil }
        let text = String(old[..<at]) + quoted + old[at...]
        return Change(text: text, caret: text.index(text.startIndex, offsetBy: prefix + quoted.count))
    }

    /// A new line typed at `start` on a quoted line carries the quote on: the same `>`s, a space
    /// after. On a quoted line with nothing in it yet the quote ends instead, one level of it, after
    /// a blank line (in the outer quote, if any) when the line above has text. Nil, for a plain line
    /// break, on a line that isn't quoted, with the caret among its `>`s, or in a code block outside
    /// the quote. What is after the caret stays.
    public static func continueQuote(_ text: String, at start: String.Index) -> Change? {
        guard let (from, line, opens) = quote(in: text, at: start) else { return nil }
        let quote = trailingTrimmed(opens)
        guard !line.dropFirst(opens.count).allSatisfy(\.isWhitespace) else {
            let outer = quote.lastIndex(of: ">").map { trailingTrimmed(quote[..<$0]) } ?? ""
            let above = from > text.startIndex ? text[..<text.index(before: from)].split(separator: "\n", omittingEmptySubsequences: false).last ?? "" : ""
            let aboveText = above.prefixMatch(of: opening).map { above[$0.range.upperBound...] } ?? above
            let kept = outer.allSatisfy(\.isWhitespace) ? "" : outer
            let ended = (aboveText.allSatisfy(\.isWhitespace) ? "" : kept + "\n") + (kept.isEmpty ? "" : kept + " ")
            let result = String(text[..<from]) + ended + text[start...]
            return Change(text: result, caret: result.index(result.startIndex, offsetBy: text.distance(from: text.startIndex, to: from) + ended.count))
        }
        let next = "\n" + quote + " "
        let result = String(text[..<start]) + next + text[start...]
        return Change(text: result, caret: result.index(result.startIndex, offsetBy: text.distance(from: text.startIndex, to: start) + next.count))
    }

    /// `pasted` at `start` on a quoted line, each line after the first opened as the caret's line
    /// is (`> `, `> > `), a blank one with the bare quote to keep it going, the last whatever it
    /// holds, for what follows. Nil for one line, or where `continueQuote` would give a plain break.
    public static func quotePasted(_ text: String, at start: String.Index, pasted: String) -> String? {
        let lines = pasted.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1, let opens = quote(in: text, at: start)?.opens else { return nil }
        let quote = trailingTrimmed(opens)
        return lines.enumerated().map { at, line in
            at == 0 ? String(line) : !line.isEmpty || at == lines.count - 1 ? quote + " " + line : quote
        }.joined(separator: "\n")
    }

    private static func trailingTrimmed(_ text: some StringProtocol) -> String {
        String(text.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
    }

    /// A quote's start on a line: up to three spaces (four make it a code block), then one `>` or
    /// more, each with the space after it, if any.
    nonisolated(unsafe) private static let opening = /^ {0,3}(?:>[ \t]?)+/

    /// The quote the line at `start` opens with, the line and where it starts; nil for a line that
    /// isn't quoted, a caret among its `>`s, or a line in a code block outside the quote (one inside
    /// it is the quote's own text).
    private static func quote(in text: String, at start: String.Index) -> (from: String.Index, line: Substring, opens: Substring)? {
        let from = text[..<start].lastIndex(of: "\n").map(text.index(after:)) ?? text.startIndex
        let line = text[from...].prefix { $0 != "\n" }
        guard let match = line.prefixMatch(of: opening), match.range.upperBound <= start,
              !fenced(text, before: from, depth: line[match.range].count(where: { $0 == ">" })) else { return nil }
        return (from, line, line[match.range])
    }

    /// Whether the line at `from` is in a fenced code block, counting the fences quoted less deeply
    /// than `depth` on the lines before it.
    private static func fenced(_ text: String, before from: String.Index, depth: Int) -> Bool {
        var fenced = false
        for line in text[..<from].split(separator: "\n", omittingEmptySubsequences: false) {
            guard let fence = line.prefixMatch(of: /^[ \t]*((?:>[ \t]?)*)[ \t]*(?:```|~~~)/) else { continue }
            if fence.output.1.count(where: { $0 == ">" }) < depth { fenced.toggle() }
        }
        return fenced
    }
}
