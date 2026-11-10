import Foundation

/// A task list item's check (`- [ ]`, `- [x]`), as apron-web's `task_lists` rule draws it.
public struct MessageTask: Hashable, Sendable {
    public var done: Bool
    /// The source line its marker is on, from 0 (markdown-it's `data-task-line`): the line
    /// `TaskList.toggled` rewrites.
    public var line: Int

    public init(done: Bool, line: Int) {
        self.done = done
        self.line = line
    }
}

/// GitHub task lists in a Markdown body, as apron-web's `task-list.ts`.
public enum TaskList {
    /// The source with the task on `line` done or not, or nil when that line holds no marker or
    /// it is already as asked. Only the character between the brackets changes; bidi overrides,
    /// which the message shows without, stay where they were written.
    public static func toggled(_ source: String, line: Int, done: Bool) -> String? {
        var lines = lines(of: source, keepingEnds: true)
        guard lines.indices.contains(line) else { return nil }
        let written = Array(lines[line].unicodeScalars)
        let kept = written.indices.filter { !(0x202A ... 0x202E).contains(written[$0].value) }
        let shown = String(String.UnicodeScalarView(kept.map { written[$0] }))
        guard let match = shown.firstMatch(of: linePattern), (match.2 != " ") != done else { return nil }
        var out = written
        out[kept[match.1.unicodeScalars.count + 1]] = done ? "x" : " "
        lines[line] = String(String.UnicodeScalarView(out))
        return lines.joined()
    }

    /// A marker at the start of an item's text: `[ ]`, `[x]` or `[X]`, then spaces or tabs or the
    /// end. `length` counts characters, the spaces after it included.
    static func marker(_ text: String) -> (done: Bool, length: Int)? {
        guard let match = text.prefixMatch(of: markerPattern) else { return nil }
        return (match.1 != " ", text[match.range].count)
    }

    /// The text's lines as CommonMark ends them: `\r\n`, `\r` or `\n`.
    static func lines(of text: String, keepingEnds: Bool = false) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        var scalars = text.unicodeScalars[...]
        while let scalar = scalars.popFirst() {
            guard scalar == "\n" || scalar == "\r" else { current.append(scalar); continue }
            if keepingEnds { current.append(scalar) }
            if scalar == "\r", scalars.first == "\n" {
                scalars.removeFirst()
                if keepingEnds { current.append("\n") }
            }
            out.append(String(current))
            current = String.UnicodeScalarView()
        }
        out.append(String(current))
        return out
    }

    nonisolated(unsafe) private static let markerPattern = /\[([ xX])\](?:[ \t]+|$)/
    /// What opens the marker's blocks (`>`, list markers, indentation), then the marker.
    nonisolated(unsafe) private static let linePattern = /^((?:[ \t]*(?:>|[-*+](?=[ \t])|\d{1,9}[.)](?=[ \t])))*[ \t]*)\[([ xX])\]/
}
