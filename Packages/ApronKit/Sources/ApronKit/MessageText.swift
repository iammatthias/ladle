import Foundation

/// A message body as apron-web renders it (§3.5, §3.5.2): `markdown` as CommonMark with GitHub
/// tables and strikethrough, raw HTML left as text, and a typed line break kept (markdown-it's
/// `breaks: true`), in blocks (`MessageBlock`); `plain` as one paragraph. In either format each
/// bare `http(s)` URL and §A.4 `apron:?` link is linked, except inside code and existing links.
/// A link whose scheme apron-web would not link (`javascript:`, another app's) is dropped.
/// Bidirectional overrides are dropped too (§3.5.2). With a custom emoji catalog, each key it
/// has outside code and links carries `CustomEmojiKey`, for the app to show as the emoji's
/// image. With `rooms`, each `#room_id` outside code and links (Appendix A.3) that it gives a
/// title for shows as `#title`, carries `RoomReferenceKey`, and links to the room, as
/// apron-web's room chips; any other `#word` stays text. With `links`, an Apron link written as
/// its own URL that it reads as a place shows as its `LinkChip`'s words. Mentions are marked
/// outside code and links.
public enum MessageText {
    /// CommonMark that isn't a message, such as a room's `description` or `server.welcome`.
    public static func markdown(_ text: String, emoji: EmojiCatalog? = nil) -> [MessageBlock] {
        blocks(["text": .string(text), "format": "markdown"], emoji: emoji)
    }

    public static func blocks(_ body: JSONValue?, emoji: EmojiCatalog? = nil, rooms: ((String) -> String?)? = nil,
                              links: ((URL) -> LinkChip?)? = nil, mentions: [String: String] = [:], you: String? = nil,
                              absent: Set<String> = []) -> [MessageBlock] {
        let text = TextDirection.withoutOverrides(body?["text"]?.stringValue ?? "")
        guard body?["format"]?.stringValue == "markdown" else {
            return text.isEmpty ? [] : [.paragraph(decorated(AttributedString(text), emoji: emoji, rooms: rooms, links: links, mentions: mentions, you: you, absent: absent))]
        }
        var options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        options.appliesSourcePositionAttributes = true
        guard var parsed = try? AttributedString(markdown: text, options: options) else {
            return [.paragraph(decorated(AttributedString(text), emoji: emoji, rooms: rooms, links: links, mentions: mentions, you: you, absent: absent))]
        }
        for run in parsed.runs.reversed() where run.inlinePresentationIntent?.contains(.softBreak) == true {
            var hard = AttributedString("\n", attributes: run.attributes)
            hard.inlinePresentationIntent = nil
            parsed.replaceSubrange(run.range, with: hard)
        }
        return BlockReader.blocks(parsed, source: text).map {
            $0.mapText { decorated(spoilered($0), emoji: emoji, rooms: rooms, links: links, mentions: mentions, you: you, absent: absent) }
        }
    }

    /// Each Markdown `||text||` outside code as a spoiler (`SpoilerKey`), its bars gone, as
    /// apron-web's rule (#294), which follows strikethrough with `|` for `~`: a pair of bars opens
    /// before text and closes after it, so `a || b` stays as written; a spoiler holds emphasis,
    /// links, code and chips; one inside another is part of it; and in an odd run of bars the one
    /// left over stays as text, outside the spoiler (`|||x|||` is `|`, `x` hidden, `|`). Inline
    /// only: one block's text at a time. Unlike the web, a bar written escaped (`\|`) counts, since
    /// the parser has dropped the backslash by now.
    static func spoilered(_ text: AttributedString) -> AttributedString {
        let characters = Array(text.characters)
        guard characters.count >= 4, characters.contains("|") else { return text }
        var code = [Bool](repeating: false, count: characters.count)
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            let lower = text.characters.distance(from: text.startIndex, to: run.range.lowerBound)
            for at in lower ..< lower + text[run.range].characters.count { code[at] = true }
        }
        var markers: [(at: Int, opens: Bool, closes: Bool)] = []
        var at = 0
        while at < characters.count {
            guard characters[at] == "|", !code[at] else { at += 1; continue }
            var end = at
            while end < characters.count, characters[end] == "|", !code[end] { end += 1 }
            let opens = end < characters.count && !characters[end].isWhitespace
            let closes = at > 0 && !characters[at - 1].isWhitespace
            var mark = at + ((end - at) % 2 == 1 && opens ? 1 : 0)
            while mark + 1 < end { markers.append((mark, opens, closes)); mark += 2 }
            at = end
        }
        var open: [Int] = []
        var pairs: [(from: Int, to: Int)] = []
        for marker in markers {
            if marker.closes, let opener = open.popLast() {
                pairs.append((opener, marker.at))
            } else if marker.opens {
                open.append(marker.at)
            }
        }
        let spoilers = pairs.filter { pair in !pairs.contains { $0.from < pair.from && pair.to < $0.to } }.sorted { $0.from < $1.from }
        guard !spoilers.isEmpty else { return text }
        var out = text
        let index = { (offset: Int) in out.characters.index(out.startIndex, offsetBy: offset) }
        for (number, spoiler) in spoilers.enumerated() {
            out[index(spoiler.from + 2) ..< index(spoiler.to)][SpoilerKey.self] = number
        }
        for bars in pairs.flatMap({ [$0.from, $0.to] }).sorted(by: >) {
            out.removeSubrange(index(bars) ..< index(bars + 2))
        }
        return out
    }

    /// The body's blocks as one string (`MessageBlock.flattened`), for its runs.
    public static func attributed(_ body: JSONValue?, emoji: EmojiCatalog? = nil, rooms: ((String) -> String?)? = nil,
                                  links: ((URL) -> LinkChip?)? = nil, mentions: [String: String] = [:], you: String? = nil,
                                  absent: Set<String> = []) -> AttributedString {
        MessageBlock.flattened(blocks(body, emoji: emoji, rooms: rooms, links: links, mentions: mentions, you: you, absent: absent))
    }

    /// One block's text with its links checked, bare links linked and its chips marked.
    private static func decorated(_ text: AttributedString, emoji: EmojiCatalog?, rooms: ((String) -> String?)?,
                                  links: ((URL) -> LinkChip?)?, mentions: [String: String], you: String?,
                                  absent: Set<String>) -> AttributedString {
        var out = text
        var bare: [(offset: Int, length: Int, url: URL)] = []
        var unsafe: [Range<AttributedString.Index>] = []
        for run in out.runs {
            if let link = run.link {
                if !linkable(link) { unsafe.append(run.range) }
                continue
            }
            if run.inlinePresentationIntent?.contains(.code) == true { continue }
            let runText = String(out[run.range].characters)
            let start = out.unicodeScalars.distance(from: out.startIndex, to: run.range.lowerBound)
            for (range, url) in bareLinks(in: runText) {
                bare.append((start + runText.unicodeScalars.distance(from: runText.startIndex, to: range.lowerBound),
                             runText.unicodeScalars.distance(from: range.lowerBound, to: range.upperBound), url))
            }
        }
        for range in unsafe { out[range].link = nil }
        for link in bare {
            let lower = out.unicodeScalars.index(out.startIndex, offsetBy: link.offset)
            out[lower ..< out.unicodeScalars.index(lower, offsetBy: link.length)].link = link.url
        }
        if let links { markLinkChips(in: &out, links, you: you, absent: absent) }
        if let rooms { markRooms(in: &out, rooms) }
        if let emoji { markKeys(in: &out, emoji) }
        markRoles(in: &out)
        markMentions(in: &out, mentions, you: you, absent: absent)
        return out
    }

    /// Each `@&role` outside code and links as a role chip (`RoleMentionKey`) that reads `@role`
    /// and opens nothing, whether or not anyone holds the role, as apron-web's `mentionChip`. It
    /// is marked before users are, so `@&mod` never reads as a mention of someone called `mod`.
    private static func markRoles(in out: inout AttributedString) {
        let text = String(out.characters)
        for written in RoleMentions.written(in: text).reversed() {
            let lower = out.unicodeScalars.index(out.startIndex, offsetBy: written.offset)
            let range = lower ..< out.unicodeScalars.index(lower, offsetBy: written.length)
            let runs = out[range].runs
            guard let first = runs.first,
                  !runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true }) else { continue }
            var replacement = AttributedString("@" + written.role, attributes: first.attributes)
            replacement[RoleMentionKey.self] = written.role
            out.replaceSubrange(range, with: replacement)
        }
    }

    /// Each `@name` or `@user_id` of a mentioned user (`mentions`: `user_id` to name), outside
    /// code and links, as a chip (`MentionKey`) linked to the user (`ApronLink.relative(user:)`),
    /// which opens their profile.
    private static func markMentions(in out: inout AttributedString, _ mentions: [String: String], you: String?,
                                     absent: Set<String>) {
        for (id, name) in mentions {
            for token in Set(["@" + name, "@" + id]) {
                var search = out.startIndex ..< out.endIndex
                while let range = out[search].range(of: token) {
                    search = range.upperBound ..< out.endIndex
                    if out[range].runs.contains(where: {
                        $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true || $0[RoleMentionKey.self] != nil
                    }) { continue }
                    out[range][MentionKey.self] = MentionChip(userID: id, isYou: id == you, isAbsent: absent.contains(id))
                    out[range].link = ApronLink.relative(user: id)
                }
            }
        }
    }

    /// Each link written as its own URL (bare, or `<…>`) that `chip` reads as a place, outside
    /// code, as its chip, the link kept as written; a link with words of its own stays them. A
    /// user's chip is a mention (`MentionKey`).
    private static func markLinkChips(in out: inout AttributedString, _ chip: (URL) -> LinkChip?, you: String?,
                                      absent: Set<String>) {
        for (link, range) in out.runs[\.link].reversed() {
            guard let link, let first = out[range].runs.first,
                  !out[range].runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }),
                  asWritten(String(out[range].characters)) == asWritten(link.absoluteString), let found = chip(link) else { continue }
            var replacement = AttributedString(found.label, attributes: first.attributes)
            if case .user(let id) = found.kind {
                replacement[MentionKey.self] = MentionChip(userID: id, isYou: id == you, isAbsent: absent.contains(id))
            } else {
                replacement[LinkChipKey.self] = LinkChipPart(chip: found, isDetail: false)
                if let detail = found.detail {
                    var after = AttributedString(detail, attributes: first.attributes)
                    after[LinkChipKey.self] = LinkChipPart(chip: found, isDetail: true)
                    replacement += after
                }
            }
            out.replaceSubrange(range, with: replacement)
        }
    }

    /// A link or its text as it reads, its percent-encoding decoded, so an autolink whose href
    /// Markdown encoded (`<https://link.apron.chat/#room=général>`) still is its own URL.
    private static func asWritten(_ text: String) -> String { text.removingPercentEncoding ?? text }

    /// Each `#room_id` that `title` names, outside code and links, as a chip: `#title`, linked.
    private static func markRooms(in out: inout AttributedString, _ title: (String) -> String?) {
        let text = String(out.characters)
        var chips: [(offset: Int, length: Int, id: String, title: String)] = []
        for match in RoomMentions.reference.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let idRange = Range(match.range(at: 1), in: text) else { continue }
            let id = String(text[idRange])
            guard let name = title(id) else { continue }
            chips.append((text.unicodeScalars.distance(from: text.startIndex, to: whole.lowerBound), text[whole].unicodeScalars.count, id, name))
        }
        for chip in chips.reversed() {
            let lower = out.unicodeScalars.index(out.startIndex, offsetBy: chip.offset)
            let range = lower ..< out.unicodeScalars.index(lower, offsetBy: chip.length)
            let runs = out[range].runs
            guard let first = runs.first,
                  !runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true }) else { continue }
            var replacement = AttributedString("#" + TextDirection.isolated(chip.title), attributes: first.attributes)
            replacement.link = RoomMentions.link(to: chip.id)
            replacement[RoomReferenceKey.self] = chip.id
            out.replaceSubrange(range, with: replacement)
        }
    }

    /// Each key the catalog has, in runs that are neither code nor a link.
    private static func markKeys(in out: inout AttributedString, _ catalog: EmojiCatalog) {
        var keys: [(offset: Int, length: Int, key: String)] = []
        for run in out.runs where run.link == nil && run.inlinePresentationIntent?.contains(.code) != true {
            let runText = String(out[run.range].characters)
            let start = out.unicodeScalars.distance(from: out.startIndex, to: run.range.lowerBound)
            for range in EmojiKeys.ranges(in: runText, known: { catalog[$0] != nil }) {
                keys.append((start + runText.unicodeScalars.distance(from: runText.startIndex, to: range.lowerBound),
                             runText.unicodeScalars.distance(from: range.lowerBound, to: range.upperBound), String(runText[range])))
            }
        }
        for key in keys {
            let lower = out.unicodeScalars.index(out.startIndex, offsetBy: key.offset)
            out[lower ..< out.unicodeScalars.index(lower, offsetBy: key.length)][CustomEmojiKey.self] = key.key
        }
    }

    /// The distinct code spans and blocks in the text as rendered, in order, such as the token
    /// in a server's `/invite-device` notice, for copying on their own.
    public static func code(_ body: JSONValue?) -> [String] {
        var seen = Set<String>()
        let text = attributed(body)
        return text.runs.compactMap { run in
            guard run.inlinePresentationIntent?.contains(.code) == true else { return nil }
            let code = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            return code.isEmpty || !seen.insert(code).inserted ? nil : code
        }
    }

    /// The distinct links in the text as rendered, in order; without those in a spoiler when
    /// `inSpoilers` is false, as a link preview leaves them (#294).
    public static func links(_ body: JSONValue?, inSpoilers: Bool = true) -> [URL] {
        var seen = Set<URL>()
        return attributed(body).runs.filter { inSpoilers || $0[SpoilerKey.self] == nil }.compactMap(\.link).filter { seen.insert($0).inserted }
    }

    /// apron-web's `BARE_URL` on unescaped text: from `http(s)://`, or `apron:?` where a scheme
    /// could start, to whitespace, `<`, `>` or `"`.
    private static let bareURL = try! NSRegularExpression(
        pattern: #"(?:\bhttps?://|(?<![A-Za-z0-9_+.-])apron:\?)[^\s<>"]+"#, options: .caseInsensitive)
    private static let complete = try! NSRegularExpression(pattern: #"^(?:https?://[^/?#]|apron:\?.)"#, options: .caseInsensitive)

    /// Bare links in plain text. Trailing punctuation is left out, as is a closing `)` with no
    /// opening one in the link, so "(see https://example.com)." links just the URL.
    static func bareLinks(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        bareURL.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let found = Range(match.range, in: text) else { return nil }
            var candidate = text[found]
            while true {
                let trimmed = candidate.dropLastWhile { ".,:;!?'*_~&".contains($0) }
                let closes = trimmed.count { $0 == ")" }, opens = trimmed.count { $0 == "(" }
                candidate = trimmed.hasSuffix(")") && closes > opens ? trimmed.dropLast() : trimmed
                if candidate == trimmed { break }
            }
            let written = String(candidate)
            guard complete.firstMatch(in: written, range: NSRange(written.startIndex..., in: written)) != nil,
                  let url = URL(string: written) else { return nil }
            return (candidate.startIndex ..< candidate.endIndex, url)
        }
    }

    /// The schemes apron-web's sanitizer lets a link keep, Apron's own included.
    static func linkable(_ url: URL) -> Bool {
        ["http", "https", "ftp", "ftps", "mailto", "tel", "callto", "sms", "cid", "xmpp", "matrix", "apron"]
            .contains(url.scheme?.lowercased() ?? "")
    }
}

private extension Substring {
    func dropLastWhile(_ predicate: (Character) -> Bool) -> Substring {
        var end = endIndex
        while end > startIndex, predicate(self[index(before: end)]) { end = index(before: end) }
        return self[startIndex ..< end]
    }
}

/// A mention chip in rendered text: who, whether it is you (accent), and whether they aren't a
/// member of the room or thread (greyed, apron-web #318).
public struct MentionChip: Hashable, Sendable {
    public var userID: String
    public var isYou: Bool
    public var isAbsent = false
}

/// Marks a spoiler's text (`MessageText.spoilered`), by its number in the block, hidden until
/// it is shown.
public enum SpoilerKey: AttributedStringKey {
    public typealias Value = Int
    public static let name = "ApronSpoiler"
}

/// Marks a mention in rendered text (`MessageText.attributed`).
public enum MentionKey: AttributedStringKey {
    public typealias Value = MentionChip
    public static let name = "ApronMention"
}

/// Marks a custom emoji's key in rendered text (`MessageText`); the value is the key.
public enum CustomEmojiKey: AttributedStringKey {
    public typealias Value = String
    public static let name = "ApronCustomEmojiKey"
}
