import Foundation

extension MessageText {
    /// A body as plain text for where it is not rendered (a reply's quote, a one-line preview),
    /// as apron-web's `plainTextOf`: a `markdown` body without its syntax, so `**0 errors**` reads
    /// "0 errors", code keeps what is in it and a link shows its text, with each block on its own
    /// line and typed line breaks kept (`breaks: true`), and each spoiler `▒▒▒▒▒` however long
    /// (#294). Any other format is the text as written.
    /// Mentions stay as written but for a role's, which reads `@role` as its chip does, outside
    /// code; bidirectional overrides are dropped (§3.5.2).
    public static func plain(_ body: JSONValue?) -> String {
        let text = TextDirection.withoutOverrides(body?["text"]?.stringValue ?? "")
        guard !text.isEmpty, body?["format"]?.stringValue == "markdown" else { return roleChips(text) }
        let breaking = text.replacingOccurrences(of: "\n", with: "  \n")
        var options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        options.appliesSourcePositionAttributes = true
        guard let parsed = try? AttributedString(markdown: breaking, options: options) else { return text }
        let lines = TaskList.lines(of: breaking).map { Array($0.utf8) }
        var blocks: [(id: Int?, range: Range<AttributedString.Index>)] = []
        for run in parsed.runs {
            let id = run.presentationIntent?.components.first?.identity
            if let last = blocks.last, last.id == id {
                blocks[blocks.count - 1].range = last.range.lowerBound ..< run.range.upperBound
            } else {
                blocks.append((id, run.range))
            }
        }
        var out = ""
        for (index, block) in blocks.enumerated() {
            if index > 0 { out += "\n" }
            let text = spoilered(AttributedString(parsed[block.range]))
            var spoiler: Int?
            for (at, run) in text.runs.enumerated() {
                if let hidden = run[SpoilerKey.self] {
                    if hidden != spoiler { out += spoilerMask }
                    spoiler = hidden
                    continue
                }
                spoiler = nil
                var written = String(text[run.range].characters)
                if at == 0, let marker = taskMarker(run, written, lines) { written.removeFirst(marker) }
                let code = run.inlinePresentationIntent?.contains(.code) == true
                    || run.presentationIntent?.components.contains { if case .codeBlock = $0.kind { true } else { false } } == true
                out += code ? written : roleChips(written)
            }
        }
        return out.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The length of a task list item's marker that starts this run of a list item's paragraph,
    /// as `BlockReader` finds it. A marker that ends its paragraph has no space after it (the
    /// paragraph's trailing spaces are gone), so it stays text.
    private static func taskMarker(_ run: AttributedString.Runs.Run, _ written: String, _ lines: [[UInt8]]) -> Int? {
        guard let components = run.presentationIntent?.components, case .paragraph? = components.first?.kind,
              case .listItem? = components.dropFirst().first?.kind, run.inlinePresentationIntent?.contains(.code) != true,
              let position = run.markdownSourcePosition, lines.indices.contains(position.startLine - 1),
              lines[position.startLine - 1].indices.contains(position.startColumn - 1),
              lines[position.startLine - 1][position.startColumn - 1] == UInt8(ascii: "["),
              let marker = TaskList.marker(written), marker.length < written.count || written.last?.isWhitespace == true else { return nil }
        return marker.length
    }

    /// What shows for a spoiler where text isn't rendered, as apron-web's.
    public static let spoilerMask = "▒▒▒▒▒"

    /// Markdown as written with each spoiler (`spoilered`) as `mask`, for VoiceOver, which reads
    /// the text as written.
    public static func maskingSpoilers(_ written: String, as mask: String) -> String {
        let text = spoilered(AttributedString(written))
        var out = ""
        var spoiler: Int?
        for run in text.runs {
            if let hidden = run[SpoilerKey.self] {
                if hidden != spoiler { out += mask }
                spoiler = hidden
            } else {
                spoiler = nil
                out += String(text[run.range].characters)
            }
        }
        return out
    }

    /// What a body's embeds are, in a word, for a preview of a message with no text (a quote, a
    /// room's last message, a reminder), as apron-web's `embedsLabel`: live text still being
    /// appended, a terminal by its title, else an attachment. Nil without any.
    public static func embedsLabel(_ body: JSONValue?) -> String? {
        let embeds = (body?["embeds"]?.arrayValue ?? []).compactMap(Embed.init)
        guard !embeds.isEmpty else { return nil }
        if embeds.contains(where: \.isAppend) { return "Live text" }
        if let terminal = embeds.first(where: { $0.kind == "terminal" }) {
            let title = TextDirection.withoutOverrides(terminal.title ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return title.isEmpty ? "Terminal" : "Terminal: \(title)"
        }
        return "Attachment"
    }

    /// `@&role` as its chip reads, `@role`.
    private static func roleChips(_ text: String) -> String {
        RoleMentions.reference.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "@$1")
    }

    /// The first `lines` non-empty lines of `plain`, cut to about `max` characters, as apron-web's
    /// `messageSnippet`: one line of about 120 for a reply's quote, three of about 280 for a card.
    public static func snippet(_ body: JSONValue?, lines: Int = 1, max: Int = 120) -> String {
        let kept = plain(body).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = kept.prefix(lines).joined(separator: "\n")
        guard text.count > max else { return text }
        return text.prefix(max - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

extension ServerSession {
    /// What the reaction picker names above itself, as apron-web's ("React to Ada" and the
    /// message's first line), since new messages can scroll the message away under the sheet.
    public func reactCaption(for message: MessageSnapshot) -> (lead: String, text: String) {
        let text = MessageText.snippet(message.body)
        return ("React to \(TextDirection.isolated(displayName(for: message.from)))",
                text.isEmpty ? MessageText.embedsLabel(message.body) ?? "Empty message" : text)
    }
}
