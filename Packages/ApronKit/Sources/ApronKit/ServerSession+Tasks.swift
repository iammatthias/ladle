import Foundation

extension ServerSession {
    /// Whether you may save the text of someone else's message: it shares its text with those
    /// it mentions, you among them, on a server with `ext:editors` (`Editors`). Nothing else of
    /// it is yours to change.
    public func maySaveSharedText(_ message: MessageSnapshot) -> Bool {
        guard status == .signedIn, mayWrite, server?.has("edit") == true, server?.has("ext:editors") == true,
              let you, !isYou(message.from.userID) else { return false }
        return Editors.mayEditText(message, userID: you.userID)
    }

    /// Who saved this snapshot, when someone it mentions did (`edited_by`), only where the server
    /// has `ext:editors` and so is the one saying it.
    public func editedBy(_ message: MessageSnapshot) -> String? {
        guard server?.has("ext:editors") == true else { return nil }
        return Editors.editedBy(message)
    }

    /// Whether you may tick the message's task list items, as apron-web's `caps.check`: your own
    /// Markdown message where you may edit, or one that shares its text with you
    /// (`maySaveSharedText`). Elsewhere its checks show read-only.
    public func mayCheckTasks(_ message: MessageSnapshot) -> Bool {
        guard message.body?["format"]?.stringValue == "markdown", !message.isTombstone else { return false }
        let own = status == .signedIn && mayWrite && server?.has("edit") == true && isYou(message.from.userID)
        return own || maySaveSharedText(message)
    }

    /// Ticks or clears the task on `line` (`MessageTask.line`) as an edit of the text, over any
    /// edit still unconfirmed, as apron-web's `toggleTask`: the whole message for your own, the
    /// text alone for shared text. False, sending nothing, when that line holds no task or it is
    /// already as asked.
    @discardableResult
    public func toggleTask(in message: MessageSnapshot, line: Int, done: Bool) async throws -> Bool {
        guard mayCheckTasks(message) else { return false }
        var base = pendingEdits[message.messageID]?.shown ?? store.message(message.messageID) ?? message
        guard var body = base.body?.objectValue, body["format"]?.stringValue == "markdown", let text = body["text"]?.stringValue,
              let toggled = TaskList.toggled(text, line: line, done: done) else { return false }
        body["text"] = .string(toggled)
        base.body = .object(body)
        try await save(base, in: base.roomID, textOnly: !isYou(base.from.userID))
        return true
    }
}
