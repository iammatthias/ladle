import Foundation

/// A reaction the message's sender suggests (`ext:suggest_reactions`): the entry (§4.7), and what
/// reacting with it means, where the sender says.
public struct SuggestedReaction: Hashable, Sendable {
    public var emoji: String
    public var label: String?

    public init(emoji: String, label: String? = nil) {
        self.emoji = emoji
        self.label = label
    }
}

/// `ext:suggest_reactions`: a message's `ext.suggest_reactions {emojis, scope?, labels?}`, read on
/// any server, as apron-web's `suggestedReactions`.
public enum SuggestedReactions {
    /// The most suggestions shown on one message, as apron-web's `SUGGESTIONS_MAX`.
    public static let most = 12
    /// The longest label shown, in characters, as apron-web's `LABEL_MAX`.
    static let longestLabel = 120

    /// The suggestions `message` offers the viewer, in the sender's order, each entry once: none on
    /// a tombstone, none where `emojis` is not an array, and none where the scope leaves the viewer
    /// out (`"mentioned"` and none of `isViewer`'s ids in `body.mentions`, or a scope unknown here).
    public static func offered(in message: MessageSnapshot, to isViewer: (String) -> Bool) -> [SuggestedReaction] {
        guard !message.isTombstone, let suggest = message.ext?["suggest_reactions"], let emojis = suggest["emojis"]?.arrayValue else { return [] }
        switch suggest["scope"] {
        case nil, .string("all"): break
        case .string("mentioned"): guard message.mentionIDs.contains(where: isViewer) else { return [] }
        default: return []
        }
        let labels = suggest["labels"]?.objectValue ?? [:]
        var seen = Set<String>()
        var offered: [SuggestedReaction] = []
        for case .string(let emoji) in emojis where !emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key = ReactionEntry.key(emoji)
            guard seen.insert(key).inserted else { continue }
            offered.append(SuggestedReaction(emoji: emoji, label: label(for: key, in: labels)))
            if offered.count == most { break }
        }
        return offered
    }

    /// The label whose property is the same entry as `key`, on one line, cut at `longestLabel`.
    /// A sender gives one label per entry; where it gives two, the first in code point order wins,
    /// so the choice does not depend on the object's key order.
    private static func label(for key: String, in labels: [String: JSONValue]) -> String? {
        for entry in labels.keys.sorted(by: codePointLess) where ReactionEntry.key(entry) == key {
            guard case .string(let value) = labels[entry] else { continue }
            let line = ReactionEntry.oneLine(value)
            guard !line.isEmpty else { return nil }
            return line.count > longestLabel ? String(line.prefix(longestLabel - 1)) + "…" : line
        }
        return nil
    }
}

/// One chip of a message's reaction bar: an entry, who reacted with it, and, where the sender
/// suggested it, what it means. A suggestion nobody has made is a chip at 0.
public struct ReactionChip: Hashable, Sendable {
    public var emoji: String
    /// In code point order; empty for a suggestion nobody has made.
    public var userIDs: [String]
    /// What reacting with it means (`ext:suggest_reactions` `labels`).
    public var label: String?
    public var isSuggested: Bool

    public var key: String { ReactionEntry.key(emoji) }
    public var count: Int { userIDs.count }
    /// Shown faded, apart from the reactions users made.
    public var isUnmade: Bool { isSuggested && userIDs.isEmpty }
}

public enum ReactionChips {
    /// The chips of a bar: the suggestions first, in the sender's order, whether or not anyone
    /// reacted with them, so they don't move as people answer; then the other reactions in their
    /// order.
    public static func chips(_ made: [ReplayStore.ReactionSummary], suggestions: [SuggestedReaction]) -> [ReactionChip] {
        var byKey = Dictionary(made.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var chips: [ReactionChip] = suggestions.map { suggestion in
            let summary = byKey.removeValue(forKey: ReactionEntry.key(suggestion.emoji))
            return ReactionChip(emoji: summary?.emoji ?? suggestion.emoji, userIDs: summary?.userIDs ?? [], label: suggestion.label, isSuggested: true)
        }
        for summary in made where byKey[summary.key] != nil {
            chips.append(ReactionChip(emoji: summary.emoji, userIDs: summary.userIDs, label: nil, isSuggested: false))
        }
        return chips
    }
}

extension ServerSession {
    /// The reaction bar of `message`: its reactions, with its sender's suggestions where this user
    /// can react (capability `reactions`, signed in, and allowed to write) and the scope covers
    /// them. Empty when there is nothing to show.
    public func reactionChips(on message: MessageSnapshot) -> [ReactionChip] {
        let made = store.reactions(on: message.messageID) ?? []
        let canReact = status == .signedIn && server?.has("reactions") == true && mayWrite
        let suggestions = canReact ? SuggestedReactions.offered(in: message, to: isYou) : []
        return ReactionChips.chips(made, suggestions: suggestions)
    }
}

extension ReactionEntry {
    /// A text reaction's text (`ext:text_reactions`): `[`, a text that is not empty, holds no
    /// `[`, `]` or control character and neither starts nor ends with whitespace, then `]`. Shown
    /// on one line, plain, without bidi overrides. Nil for any other entry.
    public static func text(_ entry: String) -> String? {
        // By scalar: `[` followed by a combining mark is one Character.
        let scalars = Array(entry.unicodeScalars)
        guard scalars.count > 2, scalars.first == "[", scalars.last == "]" else { return nil }
        let inner = scalars[1 ..< scalars.count - 1]
        guard !inner.contains(where: { $0 == "[" || $0 == "]" || $0.properties.generalCategory == .control }),
              let first = inner.first, let last = inner.last,
              !first.properties.isWhitespace, !last.properties.isWhitespace else { return nil }
        let line = oneLine(String(String.UnicodeScalarView(inner)))
        // Text with nothing to see, such as zero-width characters alone, stays a placeholder.
        let visible = line.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .format, .spaceSeparator, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        return visible ? line : nil
    }

    /// `text` on one line: without bidi overrides, each run of whitespace one space, trimmed.
    static func oneLine(_ text: String) -> String {
        TextDirection.withoutOverrides(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
