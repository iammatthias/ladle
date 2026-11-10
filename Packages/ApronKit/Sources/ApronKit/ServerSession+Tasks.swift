import Foundation

extension ServerSession {
    /// Whether you may tick the message's task list items, as apron-web's `caps.check`: your own
    /// Markdown message, where you may edit. Elsewhere its checks show read-only.
    public func mayCheckTasks(_ message: MessageSnapshot) -> Bool {
        status == .signedIn && mayWrite && server?.has("edit") == true && !message.isTombstone
            && isYou(message.from.userID) && message.body?["format"]?.stringValue == "markdown"
    }

    /// Ticks or clears the task on `line` (`MessageTask.line`) as an edit of the text, over any
    /// edit still unconfirmed, as apron-web's `toggleTask`. False, sending nothing, when that line
    /// holds no task or it is already as asked.
    @discardableResult
    public func toggleTask(in message: MessageSnapshot, line: Int, done: Bool) async throws -> Bool {
        guard mayCheckTasks(message) else { return false }
        var base = pendingEdits[message.messageID]?.shown ?? store.message(message.messageID) ?? message
        guard var body = base.body?.objectValue, body["format"]?.stringValue == "markdown", let text = body["text"]?.stringValue,
              let toggled = TaskList.toggled(text, line: line, done: done) else { return false }
        body["text"] = .string(toggled)
        base.body = .object(body)
        try await save(base, in: base.roomID)
        return true
    }
}
