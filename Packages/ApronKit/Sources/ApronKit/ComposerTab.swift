import Foundation

/// The tab on the composer's top edge, as apron-web's (#366, #368): the message a reply answers,
/// by its sender and its text cut short, or that the composer is editing a sent message.
public enum ComposerTab: Hashable, Sendable {
    case reply(userID: String, name: String, snippet: String)
    /// A kept reply to a message not loaded yet: it still goes, so the tab says only that.
    case replyToUnloaded
    case editing

    /// What VoiceOver reads for it, the words a narrow tab leaves to its icon included.
    public var spoken: String {
        switch self {
        case .reply(_, let name, let snippet): snippet.isEmpty ? "Replying to \(name)" : "Replying to \(name): \(snippet)"
        case .replyToUnloaded: "Replying to a message"
        case .editing: "Editing message"
        }
    }
}

extension ServerSession {
    /// The tab for a draft in `mode`; nil for a new message.
    public func composerTab(for mode: DraftField.Mode) -> ComposerTab? {
        switch mode {
        case .new: return nil
        case .edit: return .editing
        case .reply(let id):
            guard let message = store.message(id) else { return .replyToUnloaded }
            let snippet = message.isTombstone ? "Deleted message"
                : MessageText.snippet(message.body).isEmpty ? MessageText.embedsLabel(message.body) ?? "" : MessageText.snippet(message.body)
            return .reply(userID: message.from.userID, name: displayName(for: message.from), snippet: snippet)
        }
    }
}
