import Foundation

/// A message waiting to be sent (UX spec 4.2), decided as a message when it was written: it goes
/// as a `message` whatever the server offers by then, never read again as a command.
public struct QueuedMessage: Hashable, Sendable {
    public let roomID: String
    /// `body.text` as it is to be logged: a `//` the composer read is already one `/`.
    public let text: String
    public let replyTo: LogID?
    public let mentions: [String]
    /// The `link` embeds built for its links (`DraftLinkPreviews`), sent before the uploads.
    public var links: [Embed] = []
    public let attachments: [Attachment]
}

/// Something you did that waits for the server: sent now when signed in with nothing ahead of
/// it, else on the next sign-in as the same user, in the order you did it (apron-web #338, #350).
/// It keeps its `requestID` across reconnects and relaunches, so a server that deduplicates does
/// it once (§1.2); Retry after a refusal asks again under a new one, as apron-web does, since a
/// server may answer a repeated id from what it remembers. Retry after no answer asks again as
/// the same request, since it may have gone through.
public struct QueuedAction: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case message(QueuedMessage)
        /// A save of your message as it will read (§4.4). `textOnly` saves `body.text` alone, an
        /// editor's save of someone else's shared text (`ext:editors`).
        case edit(MessageSnapshot, textOnly: Bool)
        case delete(MessageSnapshot)
        /// Your whole set of reactions on a message (§4.7).
        case reactions(on: LogID, in: String, emojis: [String])
        case join(String)
        case leave(String)
        /// A room's mute, or with no room your pause (§4.5); a nil end lifts it.
        case mute(String?, MuteEnd?)
        /// A new room, or a thread of `parent` (§4.2.4), not private: one asked for as private is
        /// checked once made, which needs the connection.
        case createRoom(title: String, description: String?, parent: String?)
    }

    public enum State: Hashable, Sendable {
        /// Waiting, or going now.
        case sending
        /// Refused, or unanswered too many times, with the reason; it waits for Retry or Discard.
        case failed(String)
        /// A message logged under this `message_id`, as its request's result named it.
        case sent(LogID)
    }

    /// The row's identity, which stays as it is retried.
    public let id: String
    /// The request `id` it goes under (§1.2).
    public internal(set) var requestID: String
    public internal(set) var kind: Kind
    /// Who did it; it goes only as that user.
    public internal(set) var userID: String?
    public let queuedAt: Date
    public internal(set) var state: State
    /// The params as the request first went, sent again unchanged under `id`: the same `id` with
    /// other params is refused (§1.2). Nil until it went.
    var sentParams: JSONValue?
    /// A message of yours read as this one's echo before its result (`adoptEcho`). The row shows
    /// it, but only the result marks the message sent, so a reading never drops it from the file.
    var echoID: LogID?

    /// The message it sends, for a message.
    public var message: QueuedMessage? {
        if case .message(let message) = kind { return message }
        return nil
    }

    public var roomID: String? {
        switch kind {
        case .message(let message): message.roomID
        case .edit(let snapshot, _), .delete(let snapshot): snapshot.roomID
        case .reactions(_, let roomID, _): roomID
        case .join(let roomID), .leave(let roomID): roomID
        case .mute(let roomID, _): roomID
        case .createRoom(_, _, let parent): parent
        }
    }

    /// The message it changes: an edit's, a delete's or a reaction set's.
    public var target: LogID? {
        switch kind {
        case .edit(let snapshot, _), .delete(let snapshot): snapshot.messageID
        case .reactions(let messageID, _, _): messageID
        default: nil
        }
    }

    /// The `message_id` the server logged a message under, once known.
    public var sentID: LogID? {
        if case .sent(let id) = state { return id }
        return nil
    }

    /// The logged message whose row this one hands over to: the result's, else its echo's.
    var shownID: LogID? { sentID ?? echoID }

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    /// Waiting and not yet taken to go (`sentParams` is fixed the moment it is): a later change
    /// to the same thing may take its place.
    var isMergeable: Bool { state == .sending && sentParams == nil }
}

extension QueuedAction.Kind {
    var readsTheClock: Bool {
        if case .mute(_, .at?) = self { true } else { false }
    }
}

/// What a room's row in the rooms list says of what you did there.
public enum QueueMark: Hashable, Sendable {
    case waiting
    case refused

    public var words: String {
        switch self {
        case .waiting: "Waiting to send"
        case .refused: "Not sent"
        }
    }
}

/// The outbox on this device, one file per account (`ServerRecord.id`): `Outbox/<id>.json` beside
/// `servers.json`, `{"version": 2, "actions": [...]}` in order, replaced whole and atomically on
/// each change, so what waits survives a relaunch and a failed write leaves the last save whole.
/// It holds no token. A message with files and a sent message handing its row over are not kept:
/// neither outlives the launch.
///
/// A file without a version was written before a message's text was fixed as it was read
/// (a55c044 and earlier kept raw composer text, read again as it went) and before Retry kept the
/// request a refusal ended: what it holds comes back failed, for you to Retry or Discard.
public struct OutboxFile: Sendable {
    public let url: URL

    static let version = 2
    static let earlierBuild = "Queued by an earlier version of Ladle."

    public init(directory: URL, id: UUID) {
        url = directory.appending(path: "Outbox").appending(path: id.uuidString + ".json")
    }

    /// Where the first file that can't be read is moved; later ones go to `<id>.unreadable-2.json`
    /// and on, so no unreadable file is ever written over.
    var asideURL: URL { url.deletingPathExtension().appendingPathExtension("unreadable.json") }

    private var asideURLs: some Sequence<URL> {
        let stem = url.deletingPathExtension()
        return (1...).lazy.map { stem.appendingPathExtension($0 == 1 ? "unreadable.json" : "unreadable-\($0).json") }
    }

    /// Every file set aside so far, gaps included.
    var setAside: [URL] {
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent + ".unreadable"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix(stem) }.map { folder.appending(path: $0) }
    }

    struct Unreadable: Error {}

    /// The kept actions: none for no file, or an empty one, which `clear` leaves where it can't
    /// delete. Throws `Unreadable` for one that is not a kept outbox.
    func read() throws -> [QueuedAction] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        guard !data.isEmpty else { return [] }
        guard let json = try? JSONValue(parsing: data), let actions = json["actions"]?.arrayValue else { throw Unreadable() }
        let kept = actions.compactMap(QueuedAction.init(kept:))
        // One action that doesn't read makes the file unreadable, never a queue missing it.
        guard kept.count == actions.count else { throw Unreadable() }
        guard json["version"] == nil else { return kept }
        return kept.map { action in
            var held = action
            if case .failed = action.state { held.sentParams = nil } else { held.state = .failed(Self.earlierBuild) }
            return held
        }
    }

    /// Moves an unreadable file aside, beside any moved before.
    func moveAside() {
        guard let free = asideURLs.first(where: { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) else { return }
        try? FileManager.default.moveItem(at: url, to: free)
    }

    func write(_ actions: [QueuedAction]) throws {
        let kept = actions.compactMap(\.kept)
        guard !kept.isEmpty else { return try clear() }
        let data = try JSONValue.object(["version": .number(String(Self.version)), "actions": .array(kept)]).serializedData()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Deletes the queue and any file set aside as unreadable.
    public func remove() {
        try? clear()
        for aside in setAside { try? FileManager.default.removeItem(at: aside) }
    }

    /// Deletes the file, or, where it can't be deleted, empties it in place, which takes no room
    /// and reads as no queue, so an action that went never comes back at the next launch.
    func clear() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
        } catch {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
        }
    }
}

/// The device couldn't save the outbox as changed, so what you asked for was not queued.
public struct OutboxNotKept: LocalizedError, Hashable, Sendable {
    public var errorDescription: String? { "This device couldn’t save it to send later." }
}

extension QueuedAction {
    /// The action as `OutboxFile` keeps it, or nil when it is not kept.
    var kept: JSONValue? {
        var fields: [String: JSONValue] = ["id": .string(id), "request_id": .string(requestID),
                                           "queued_at": .number(String(queuedAt.timeIntervalSince1970))]
        fields["user_id"] = userID.map(JSONValue.string)
        switch state {
        case .sending: break
        case .failed(let reason): fields["failed"] = .string(reason)
        case .sent: return nil
        }
        fields["sent_params"] = sentParams
        switch kind {
        case .message(let message):
            guard message.attachments.isEmpty else { return nil }
            fields["kind"] = "message"
            fields["room_id"] = .string(message.roomID)
            fields["text"] = .string(message.text)
            fields["reply_to"] = message.replyTo?.json
            fields["mentions"] = .array(message.mentions.map(JSONValue.string))
            fields["links"] = .array(message.links.map(\.json))
        case .edit(let snapshot, let textOnly):
            fields["kind"] = "edit"
            fields["snapshot"] = snapshot.json
            fields["text_only"] = .bool(textOnly)
        case .delete(let snapshot):
            fields["kind"] = "delete"
            fields["snapshot"] = snapshot.json
        case .reactions(let messageID, let roomID, let emojis):
            fields["kind"] = "reactions"
            fields["message_id"] = messageID.json
            fields["room_id"] = .string(roomID)
            fields["emojis"] = .array(emojis.map(JSONValue.string))
        case .join(let roomID):
            fields["kind"] = "join"
            fields["room_id"] = .string(roomID)
        case .leave(let roomID):
            fields["kind"] = "leave"
            fields["room_id"] = .string(roomID)
        case .createRoom(let title, let description, let parent):
            fields["kind"] = "create_room"
            fields["title"] = .string(title)
            fields["description"] = description.map(JSONValue.string)
            fields["parent_room_id"] = parent.map(JSONValue.string)
        case .mute(let roomID, let end):
            fields["kind"] = "mute"
            fields["room_id"] = roomID.map(JSONValue.string)
            switch end {
            case nil: fields["until"] = false
            case .untilChanged?: fields["until"] = true
            case .at(let date)?: fields["until"] = .number(String(date.timeIntervalSince1970))
            }
        }
        return .object(fields)
    }

    init?(kept json: JSONValue) {
        guard let id = json["id"]?.stringValue, let queuedAt = json["queued_at"]?.doubleValue else { return nil }
        let roomID = json["room_id"]?.stringValue
        let snapshot: MessageSnapshot? = if let value = json["snapshot"], case .snapshot(let message, _) = MessageFrame(params: value) { message } else { nil }
        switch json["kind"]?.stringValue {
        case "message":
            guard let roomID, let text = json["text"]?.stringValue else { return nil }
            kind = .message(QueuedMessage(roomID: roomID, text: text, replyTo: LogID(json["reply_to"]),
                                          mentions: json["mentions"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                                          links: json["links"]?.arrayValue?.compactMap(Embed.init) ?? [], attachments: []))
        case "edit":
            guard let snapshot else { return nil }
            kind = .edit(snapshot, textOnly: json["text_only"]?.boolValue ?? false)
        case "delete":
            guard let snapshot else { return nil }
            kind = .delete(snapshot)
        case "reactions":
            guard let roomID, let messageID = LogID(json["message_id"]), let emojis = json["emojis"]?.arrayValue else { return nil }
            kind = .reactions(on: messageID, in: roomID, emojis: emojis.compactMap(\.stringValue))
        case "join":
            guard let roomID else { return nil }
            kind = .join(roomID)
        case "leave":
            guard let roomID else { return nil }
            kind = .leave(roomID)
        case "create_room":
            guard let title = json["title"]?.stringValue else { return nil }
            kind = .createRoom(title: title, description: json["description"]?.stringValue, parent: json["parent_room_id"]?.stringValue)
        case "mute":
            let end: MuteEnd? = switch json["until"] {
            case .bool(true): .untilChanged
            case .number(let text): Double(text).map { .at(Date(timeIntervalSince1970: $0)) }
            default: nil
            }
            kind = .mute(roomID, end)
        default:
            return nil
        }
        self.id = id
        requestID = json["request_id"]?.stringValue ?? id
        userID = json["user_id"]?.stringValue
        self.queuedAt = Date(timeIntervalSince1970: queuedAt)
        state = json["failed"]?.stringValue.map(State.failed) ?? .sending
        sentParams = json["sent_params"]
    }
}

/// The outbox (UX spec 4.2, apron-web #338 and #350). What you do while away, or while earlier
/// actions still wait, joins it, shows at once where it will be (`timeline`, `shownReactions`,
/// `mute(of:)`), and goes once signed in again as the same user, one action at a time, in order.
///
/// Changes to the same thing merge while they wait and have never gone: one reaction set per
/// message, dropped once it is back to what the server holds; a second edit replaces the first; a
/// delete drops the edits and reactions waiting for its message; a mute replaces the one waiting
/// for the same room; a join and a leave of the same room cancel out. Once an action is taken to
/// go, before even its room is joined, its params are fixed (§1.2), so a later change queues after it.
///
/// As each goes: an edit or a reaction on a message deleted meanwhile fails with that reason; a
/// delete of a message already deleted, a join of a room already joined, a leave of a room not
/// joined, or a mute whose time is over, is dropped as done. A refusal keeps the action, failed,
/// with the server's words, for Retry or Discard; the rest go on. A dropped connection leaves it
/// to go again under its id at the next sign-in.
extension ServerSession {
    /// Away as an account this device signs back in to: what you do now waits for that sign-in.
    public var queuesWhileAway: Bool { isAway && (resumable || keptSignIn) }

    /// Whether what you do now goes, at once or queued: signed in, or away as an account this
    /// device signs back in to.
    public var acts: Bool { status == .signedIn || queuesWhileAway }

    /// Whether the server offers `capability`, or, away before this launch has heard from it, is
    /// taken to: a refusal then shows on the queued action.
    public func offers(_ capability: String) -> Bool { server?.has(capability) ?? queuesWhileAway }

    /// Whether an action asked for now joins the outbox rather than going at once.
    var queuesNow: Bool {
        guard status == .signedIn else { return queuesWhileAway }
        return outbox.contains { $0.state == .sending }
    }

    /// Queues a message and sends it now if signed in, or on the next sign-in as the same user.
    /// `text` is the `body.text` to log, sent as written. Commands are not queued: they need a
    /// connection (UX spec 4.2). Throws `OutboxNotKept`, queuing nothing, when the device can't
    /// save it.
    public func post(_ text: String, in roomID: String, replyTo: LogID? = nil, mentions: [String] = [], links: [Embed] = [],
                     attachments: [Attachment] = []) throws {
        try enqueue(.message(QueuedMessage(roomID: roomID, text: text, replyTo: replyTo, mentions: mentions, links: links, attachments: attachments)))
    }

    /// Asks again for a failed action: a refused one as a new request, one never answered as the
    /// same request, since it may have gone through (§1.2).
    /// Throws `OutboxNotKept`, leaving the action as it was, when the device can't save it: a
    /// new request id that went unsaved would be another one at the next launch.
    public func retry(_ id: String) throws {
        guard let index = outbox.firstIndex(where: { $0.id == id }) else { return }
        var next = outbox
        if next[index].isFailed, next[index].sentParams == nil { next[index].requestID = "q-" + environment.makeRequestID() }
        next[index].state = .sending
        do {
            try keep(next)
        } catch {
            unkept = (id, "retried")
            throw error
        }
        Task { await drainOutbox() }
    }

    /// The action going now, which can't be taken back.
    public var inFlightAction: String? { inFlight }

    /// Takes a queued action back. Not the one going now, which the server may already have done.
    /// Throws `OutboxNotKept`, keeping the action, when the device can't save the outbox without
    /// it: the next launch would read it back and send it.
    public func discard(_ id: String) throws {
        guard id != inFlight else { return }
        do {
            try keep(outbox.filter { $0.id != id })
        } catch {
            unkept = (id, "discarded")
            throw error
        }
    }

    /// The edit, delete and reaction actions waiting for a message, oldest first.
    public func queued(on messageID: LogID) -> [QueuedAction] {
        outbox.filter { $0.target == messageID }
    }

    /// The joins, leaves, mutes and new threads waiting for a room, oldest first.
    public func queuedRoomActions(_ roomID: String) -> [QueuedAction] {
        outbox.filter { action in
            switch action.kind {
            case .join(roomID), .leave(roomID), .mute(roomID?, _), .createRoom(_, _, roomID?): true
            default: false
            }
        }
    }

    /// The new rooms waiting to be made, which the rooms list shows under Rooms.
    public var queuedRooms: [QueuedAction] {
        outbox.filter { if case .createRoom(_, _, nil) = $0.kind { true } else { false } }
    }

    /// Your pause or resume waiting to go, if any.
    public var queuedPause: QueuedAction? {
        outbox.last { if case .mute(nil, _) = $0.kind { true } else { false } }
    }

    /// Whether anything you did in a room or its threads still waits: the rooms list marks it.
    public func hasQueued(in roomID: String) -> Bool { queueMark(in: roomID) != nil }

    /// What the rooms list marks on a room's row for what you did there or in its threads: a
    /// refusal that needs you, else something still waiting; nil when nothing is.
    public func queueMark(in roomID: String) -> QueueMark? {
        let here = outbox.filter { action in
            guard action.sentID == nil, let room = action.roomID else { return false }
            return room == roomID || store.room(room)?.parentRoomID == roomID
        }
        if here.contains(where: \.isFailed) { return .refused }
        return here.isEmpty ? nil : .waiting
    }

    /// What a queued action's row says: going now, waiting for the connection, or refused.
    public func words(for action: QueuedAction) -> String {
        let (going, later, refused): (String, String, String) = switch action.kind {
        case .message: ("Sending…", "Sends", "Not sent.")
        case .edit: ("Saving…", "Saves", "Not saved.")
        case .delete: ("Deleting…", "Deletes", "Not deleted.")
        case .reactions: ("Reacting…", "Reacts", "Reaction not sent.")
        case .join: ("Joining…", "Joins", "Not joined.")
        case .leave: ("Leaving…", "Leaves", "Not left.")
        case .mute(nil, let end): ("Saving…", end == nil ? "Resumes" : "Pauses", "Not changed.")
        case .mute(_, let end): ("Saving…", end == nil ? "Unmutes" : "Mutes", "Not changed.")
        case .createRoom(let title, _, let parent):
            ("Creating \(title)…", "Creates \(parent == nil ? "room" : "thread") \(title)", "\(title) not created.")
        }
        let words = switch action.state {
        case .failed(let reason): "\(refused) \(reason)"
        case .sent: going
        case .sending where status == .signedIn: going
        case .sending: "\(later) once \(isOffline ? "you’re back online" : "reconnected")"
        }
        if let unkept, unkept.action == action.id { return words + " Not \(unkept.change): this device couldn’t save the change." }
        return outboxNotKept && action.kept != nil ? words + " Not saved on this device." : words
    }

    /// Your reactions on a message as the chips show them: the set waiting to go, else the
    /// server's.
    public func shownReactions(on messageID: LogID) -> [ReplayStore.ReactionSummary]? {
        guard let you, let set = queuedReactions(on: messageID) else { return store.reactions(on: messageID) }
        return store.reactions(on: messageID, replacing: (you.userID, set))
    }

    /// The reaction set waiting to go for a message, the latest not refused.
    func queuedReactions(on messageID: LogID) -> [String]? {
        for action in outbox.reversed() where !action.isFailed {
            if case .reactions(messageID, _, let emojis) = action.kind { return emojis }
        }
        return nil
    }

    /// A message as an edit waiting to go will leave it, the latest not refused.
    func queuedEdit(of messageID: LogID) -> MessageSnapshot? {
        for action in outbox.reversed() where !action.isFailed {
            if case .edit(let snapshot, _) = action.kind, snapshot.messageID == messageID { return snapshot }
        }
        return nil
    }

    /// A room's mute waiting to go, the latest not refused: `.some(nil)` is an unmute.
    func queuedMute(of roomID: String?) -> MuteEnd?? {
        for action in outbox.reversed() where !action.isFailed {
            if case .mute(roomID, let end) = action.kind { return .some(end) }
        }
        return nil
    }

    /// Adds an action, merging it with what waits for the same thing, and sends what can go.
    /// Throws `OutboxNotKept`, changing nothing, when the device can't save the outbox as changed.
    func enqueue(_ kind: QueuedAction.Kind) throws {
        var next = outbox, adds = true
        switch kind {
        case .reactions(let messageID, _, let emojis):
            let isSet = { (action: QueuedAction) in action.target == messageID && { if case .reactions = action.kind { true } else { false } }() }
            next.removeAll { $0.isMergeable && isSet($0) }
            let stored = you.map { you in store.reactionSets(on: messageID).first { $0.from.userID == you.userID }?.emojis ?? [] } ?? []
            if !next.contains(where: { !$0.isFailed && isSet($0) }), Set(emojis.map(ReactionEntry.key)) == Set(stored.map(ReactionEntry.key)) {
                adds = false
            }
        case .edit(let snapshot, _):
            next.removeAll { $0.isMergeable && $0.target == snapshot.messageID && { if case .edit = $0.kind { true } else { false } }($0) }
        case .delete(let snapshot):
            next.removeAll { $0.isMergeable && $0.target == snapshot.messageID }
        case .mute(let roomID, _):
            next.removeAll { $0.isMergeable && { if case .mute(roomID, _) = $0.kind { true } else { false } }($0) }
        case .createRoom:
            break
        case .join(let roomID), .leave(let roomID):
            let opposite: QueuedAction.Kind = if case .join = kind { .leave(roomID) } else { .join(roomID) }
            if let index = next.lastIndex(where: { $0.isMergeable && $0.kind == opposite }) {
                next.remove(at: index)
                adds = false
            }
        case .message:
            break
        }
        if adds {
            let id = "q-" + environment.makeRequestID()
            next.append(QueuedAction(id: id, requestID: id, kind: kind, userID: you?.userID, queuedAt: environment.now(), state: .sending))
        }
        try keep(next)
        if adds { Task { await drainOutbox() } }
    }

    /// Makes `next` the outbox, or leaves it as it was and throws when the device can't save it.
    private func keep(_ next: [QueuedAction]) throws {
        guard next != outbox else { return }
        let (before, wasKept) = (outbox, !outboxNotKept)
        outbox = next
        guard outboxNotKept else { return }
        outbox = before
        // The failed write left the file holding `before`.
        if wasKept { outboxNotKept = false }
        throw OutboxNotKept()
    }

    /// How many times an action goes unanswered on a connection still up before it waits for
    /// you, as apron-web's `AGAIN_TRIES`.
    static let unansweredTries = 5

    /// Sends queued actions one at a time, in order. A dropped connection leaves the rest queued
    /// for the next sign-in. One not answered in time goes again at once as the same request, the
    /// timeout being its wait, until `unansweredTries`; then it fails as that request, and the rest
    /// go on.
    func drainOutbox() async {
        guard !drainingOutbox else { return }
        drainingOutbox = true
        defer { drainingOutbox = false }
        var unanswered: [String: Int] = [:]
        while status == .signedIn, let action = outbox.first(where: { $0.state == .sending }) {
            guard action.userID == nil || action.userID == you?.userID else {
                refuse(action.id, "Queued while signed in as someone else.")
                continue
            }
            do {
                inFlight = action.id
                defer { inFlight = nil }
                try await go(action)
            } catch let error as RPCError {
                let files = !(action.message?.attachments.isEmpty ?? true)
                if error.retryAfter != nil, error.limitCategory == "upload" {
                    // Only uploads are paused, for as long as a day: the text behind it goes on.
                    refuse(action.id, error.message.isEmpty ? "This server takes no more uploads for now." : error.message)
                } else if let wait = error.retryAfter {
                    try? await environment.sleep(wait)
                } else if error.code == RPCError.Code.tooLarge {
                    refuse(action.id, files ? "Too large for this server." : "Too long for this server.")
                } else {
                    refuse(action.id, error.message.isEmpty ? "The server refused it (\(error.code))." : error.message)
                }
            } catch QueueRefusal.messageDeleted {
                refuse(action.id, "That message was deleted.")
            } catch Connection.Failure.timedOut {
                unanswered[action.id, default: 0] += 1
                if unanswered[action.id, default: 0] >= Self.unansweredTries { mark(action.id, .failed("No answer from the server.")) }
            } catch {
                return
            }
        }
    }

    private enum QueueRefusal: Error {
        case messageDeleted
    }

    /// Sends one action, and takes it out of the outbox once done, or once there is nothing to do.
    private func go(_ action: QueuedAction) async throws {
        /// Nothing left to do: it went, or what it asked for is already so.
        func done(went: Bool = true) {
            outbox.removeAll { $0.id == action.id }
            if went { queueSent += 1 }
        }
        switch action.kind {
        case .edit(let snapshot, _):
            if store.message(snapshot.messageID)?.isTombstone == true { throw QueueRefusal.messageDeleted }
        case .reactions(let messageID, _, _):
            if store.message(messageID)?.isTombstone == true { throw QueueRefusal.messageDeleted }
        case .delete(let snapshot):
            if store.message(snapshot.messageID)?.isTombstone == true { return done(went: false) }
        case .join(let roomID):
            if joinedRoomIDs.contains(roomID) { return done(went: false) }
        case .leave(let roomID):
            if !joinedRoomIDs.contains(roomID), store.room(roomID) != nil { return done(went: false) }
        case .mute(_, let end):
            if let end, !end.isActive(at: environment.now()) { return done(went: false) }
        case .message, .createRoom:
            break
        }
        // Taken, before anything is awaited: from here it is this request, so a change made while
        // it goes, even while its room is joined first, queues behind it rather than merging into it.
        let (method, params) = action.sentParams.map { (Self.method(of: action.kind), $0) } ?? request(for: action.kind)
        if action.sentParams == nil, let index = outbox.firstIndex(where: { $0.id == action.id }) {
            outbox[index].sentParams = params
            // Params read off the clock (a timed mute's seconds) go only once saved: the next
            // launch would make others under the same id, which the server takes for the same
            // request (§1.2). Any other request is made again the same.
            if outboxNotKept, action.kind.readsTheClock {
                outbox[index].sentParams = nil
                throw OutboxNotKept()
            }
        }
        switch action.kind {
        case .message(let message):
            try await joinFirst(message.roomID)
            sentMessage(in: message.roomID)
        case .reactions(_, let roomID, _):
            try await joinFirst(roomID)
        default:
            break
        }
        // Gone meanwhile, as when the session forgot its outbox.
        guard outbox.contains(where: { $0.id == action.id }) else { return }
        if case .message(let message) = action.kind {
            let result = try await request(method, params, id: action.requestID)
            startWrites(for: message.attachments, listedIn: result, roomID: message.roomID)
            // The server logged nothing (§3.5.1): there is no message to hand the row to.
            if let logged = LogID(result["message_id"]) {
                mark(action.id, .sent(logged))
                queueSent += 1
            } else {
                done()
            }
            return
        }
        switch action.kind {
        case .join(let roomID): arrivals.mine(roomID)
        case .createRoom: arrivals.creating += 1
        default: break
        }
        defer { if case .createRoom = action.kind { arrivals.creating -= 1 } }
        // An edit shows as saved until its echo arrives, as a save sent at once does.
        if case .edit(let snapshot, _) = action.kind, let stored = store.message(snapshot.messageID) {
            pendingEdits[snapshot.messageID] = PendingEdit(base: stored.logID, shown: snapshot)
        }
        do {
            let result = try await request(method, params, id: action.requestID)
            if case .createRoom = action.kind, let roomID = OpaqueID.validated(result["room_id"]) { arrivals.mine(roomID) }
        } catch {
            if case .edit(let snapshot, _) = action.kind, pendingEdits[snapshot.messageID]?.shown == snapshot { pendingEdits[snapshot.messageID] = nil }
            throw error
        }
        done()
    }

    private static func method(of kind: QueuedAction.Kind) -> String {
        switch kind {
        case .message: "message"
        case .edit, .delete: "message"
        case .reactions: "reactions"
        case .join: "room_join"
        case .leave: "room_leave"
        case .mute: "status"
        case .createRoom: "room_set"
        }
    }

    /// The request an action makes when it first goes.
    private func request(for kind: QueuedAction.Kind) -> (String, JSONValue) {
        let params: JSONValue = switch kind {
        case .message(let message):
            .object(Self.messageParams(message.text, in: message.roomID, replyTo: message.replyTo, mentions: message.mentions,
                                       links: message.links, attachments: message.attachments))
        case .edit(let snapshot, true):
            ["message_id": snapshot.messageID.json, "room_id": .string(snapshot.roomID), "body": ["text": snapshot.body?["text"] ?? ""]]
        case .edit(let snapshot, false): .object(saveParams(snapshot, in: snapshot.roomID))
        case .delete(let snapshot): ["message_id": snapshot.messageID.json, "room_id": .string(snapshot.roomID), "deleted": true]
        case .reactions(let messageID, _, let emojis): ["message_id": messageID.json, "emojis": .array(emojis.map(JSONValue.string))]
        case .join(let roomID), .leave(let roomID): ["room_id": .string(roomID)]
        case .createRoom(let title, let description, let parent):
            .object(["title": .string(title)].merging(description.map { ["description": .string($0)] } ?? [:]) { $1 }
                .merging(parent.map { ["parent_room_id": .string($0)] } ?? [:]) { $1 })
        case .mute(let roomID, let end):
            .object(["mute": end?.wire(now: environment.now()) ?? .bool(false)].merging(roomID.map { ["room_id": .string($0)] } ?? [:]) { $1 })
        }
        return (Self.method(of: kind), params)
    }

    func mark(_ id: String, _ state: QueuedAction.State) {
        guard let index = outbox.firstIndex(where: { $0.id == id }) else { return }
        outbox[index].state = state
        // A failed message's row goes back to its own reading, off a message read as its echo.
        if case .failed = state { outbox[index].echoID = nil }
    }

    /// Fails an action the server refused, or that can't go: it was not done, so it no longer
    /// counts as gone, and Retry asks again as a new request.
    private func refuse(_ id: String, _ reason: String) {
        guard let index = outbox.firstIndex(where: { $0.id == id }) else { return }
        outbox[index].state = .failed(reason)
        outbox[index].sentParams = nil
        outbox[index].echoID = nil
    }

    func saveOutbox() {
        guard let outboxFile else { return }
        do {
            try outboxFile.write(outbox)
            outboxNotKept = false
            unkept = nil
        } catch {
            outboxNotKept = true
        }
    }

    /// A live creation from you that reads as the message in flight (same room, text and reply)
    /// is its echo, and its row shows that message before the result names it. The frame carries
    /// no request id (§3.5.3), so this is a reading, not a fact: another device of yours may have
    /// posted the same words. It changes only what the row shows; the result alone marks the
    /// message sent, and corrects the row if it names another id.
    func adoptEcho(_ messages: [MessageSnapshot]) {
        guard let inFlight, let index = outbox.firstIndex(where: { $0.id == inFlight }), outbox[index].state == .sending,
              let item = outbox[index].message else { return }
        for message in messages where message.logID == message.messageID && isYou(message.from.userID)
            && message.roomID == item.roomID && message.plainText == item.text && message.replyTo == item.replyTo {
            outbox[index].echoID = message.messageID
        }
    }

    /// Sent messages whose rows handed over to the logged message go once the room leaves the
    /// screen; the message then shows under its own id.
    func dropHandoffs(in roomID: String? = nil) {
        outbox.removeAll { $0.sentID != nil && (roomID == nil || $0.roomID == roomID) }
    }
}
