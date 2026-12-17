import Foundation

/// The message menu's quick reactions, as apron-web's (#248): the 3 emoji you reacted with
/// last, then 👍 ❤️ 😂 until you have your own. Only emoji sequences: a custom emoji's key
/// would need its image. ❤ and ❤️ are one (`ReactionEntry.key`).
public enum QuickReactions {
    public static let count = 3
    public static let defaults = ["👍", "❤️", "😂"]

    /// The emoji you reacted with last, latest first, with `emoji` added, each once.
    public static func remember(_ emoji: String, in recent: [String]) -> [String] {
        guard ReactionEntry.isEmojiSequence(emoji) else { return recent }
        let key = ReactionEntry.key(emoji)
        return Array(([emoji] + recent.filter { ReactionEntry.key($0) != key }).prefix(count))
    }

    /// Your latest, then the defaults you haven't used, as many as the menu takes.
    public static func shown(_ recent: [String]) -> [String] {
        var seen = Set<String>()
        var quick: [String] = []
        for emoji in recent.filter(ReactionEntry.isEmojiSequence) + defaults where seen.insert(ReactionEntry.key(emoji)).inserted {
            quick.append(emoji)
            if quick.count == count { break }
        }
        return quick
    }
}
