import Foundation

/// EXTENSIONS.md `ext:editors`, as apron-web's `editors.ts` (#242): a message's sender shares
/// the editing of its text with the users it mentions. Each user in the current `body.mentions`
/// may then save `body.text`, the server keeping every other field, and it marks such a snapshot
/// with `edited_by`. A key or value this client doesn't know shares nothing.
public enum Editors {
    /// The `ext` that shares a new message's text with the users it mentions.
    public static let sharedText: JSONValue = ["editors": ["body.text": "mentioned"]]

    /// Whether the message shares its text with the users it mentions.
    public static func sharesText(_ message: MessageSnapshot) -> Bool {
        !message.isTombstone && message.ext?["editors"]?["body.text"]?.stringValue == "mentioned"
    }

    /// Whether `userID`, who didn't send it, may save the message's text: it shares it, and
    /// mentions them.
    public static func mayEditText(_ message: MessageSnapshot, userID: String?) -> Bool {
        guard let userID, message.from.userID != userID, sharesText(message) else { return false }
        return message.mentions(userID)
    }

    /// Who saved this snapshot of the message, when not its sender (`edited_by`, set by the server).
    public static func editedBy(_ message: MessageSnapshot) -> String? {
        guard let by = message.ext?["editors"]?["edited_by"]?.stringValue, !by.isEmpty, by != message.from.userID else { return nil }
        return by
    }
}
