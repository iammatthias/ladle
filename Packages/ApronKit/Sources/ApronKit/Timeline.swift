import Foundation

/// What a timeline shows, in order: day dividers, messages, the New line, a card per thread at
/// the point the thread was created, join and leave lines, rename lines, a gap row where a hole
/// lies between two loaded spans, and queued messages last.
public enum TimelineItem: Identifiable, Sendable {
    /// `continues` is true when the previous row is the same author within five minutes.
    /// `pending` is the outbox item behind the row: a message still sending or not sent, whose
    /// snapshot is then the device's own reading of it (`QueuedAction.snapshot`), or a sent one
    /// whose row the logged message took over. Either way the row's id is the outbox item's, so
    /// the row stays one view from Send until the room leaves the screen.
    case message(MessageSnapshot, continues: Bool, pending: QueuedAction?)
    case day(Date)
    case unreadLine
    case thread(roomID: String)
    /// Consecutive membership records netted out (`MembershipLines`).
    case members(MembershipLine)
    case renamed(RoomRename)
    /// The positions between two loaded spans, whose records are not loaded (`ServerSession.fill`).
    case gap(LogSpan)

    public var id: String {
        switch self {
        case .message(let message, _, let pending): pending.map { "pending-" + $0.id } ?? message.messageID.text
        case .day(let date): "day-\(date.timeIntervalSince1970)"
        case .unreadLine: "unread"
        case .thread(let roomID): "thread-" + roomID
        case .members(let line): "members-" + line.firstLogID.text
        case .renamed(let rename): "renamed-" + rename.logID.text
        case .gap(let hole): Self.gapID(hole)
        }
    }

    /// A gap row's id: its hole's lower edge, which a fill from either side moves, so the row is
    /// remade as the hole shrinks.
    public static func gapID(_ hole: LogSpan) -> String { "gap-" + hole.lower.text }

    /// The message the row shows when the server holds it: nil for a row that is still this
    /// device's own reading of a queued message, which has nothing to react to, reply to or copy a
    /// link for.
    public var storedMessage: MessageSnapshot? {
        guard case .message(let message, _, let pending) = self else { return nil }
        if let pending, pending.sentID != message.messageID { return nil }
        return message
    }
}

extension QueuedAction {
    /// Stands in for the `message_id` while the row is this device's own reading of the message:
    /// the time it was queued, in milliseconds, as a `message_id` would be (§2.2).
    var localID: LogID { LogID(String(Int(queuedAt.timeIntervalSince1970 * 1000))) ?? LogID("0")! }

    /// The message as its row shows it before the server's snapshot arrives: from `you`, at the
    /// time it was queued, its body as `send` builds it (`//` loses a slash where the server has
    /// commands), each upload an `upload` embed without a `url` (pending), which is how the
    /// server's snapshot shows it until the write lands.
    @MainActor
    func snapshot(from: UserObject, commands: Bool) -> MessageSnapshot? {
        guard let message else { return nil }
        let (text, mentions, links, attachments, roomID, replyTo) =
            (message.text, message.mentions, message.links, message.attachments, message.roomID, message.replyTo)
        var body: [String: JSONValue] = ["text": .string(ServerSession.Draft(text: text, commands: commands).text), "format": "markdown"]
        if !mentions.isEmpty { body["mentions"] = .array(mentions.map(JSONValue.string)) }
        let embeds = links.map(\.json) + attachments.map { ServerSession.uploadEmbed($0) }
        if !embeds.isEmpty { body["embeds"] = .array(embeds) }
        return MessageSnapshot(messageID: localID, logID: localID, roomID: roomID, from: from, body: .object(body), replyTo: replyTo)
    }
}

/// A join and leave line: who a run of membership records comes to. It is keyed by the run's
/// first record, so it stays put as later ones join the run, and shows the last one's time.
public struct MembershipLine: Hashable, Sendable {
    public var firstLogID: LogID
    public var lastLogID: LogID
    public var joined: [UserObject]
    public var left: [UserObject]

    public var date: Date { Date(timeIntervalSince1970: (Double(lastLogID.text) ?? 0) / 1000) }
}

extension ServerSession {
    /// The timeline as apron-web's `buildRoomTimeline`. A thread's card sits after the last message
    /// older than its creation: its `room_id` when that is a log position, else its record's
    /// `log_id`. Membership records and renames sit at their `log_id`s among the messages and
    /// cards, each after a day pill when the day changes. Records with nothing else between them
    /// (a day pill counts) make one line, netted per user; one that nets to nothing leaves no line
    /// and does not break a sender's run. Baseline records are skipped. A gap row sits at each hole
    /// between loaded spans, and the day pill comes again after it, since the day's run is broken.
    public func timelineItems(_ roomID: String, lineBefore: LogID?, calendar: Calendar = .current) -> [TimelineItem] {
        enum Event {
            case gap(LogSpan)
            case thread(String)
            case rename(RoomRename)
            case membership(MembershipRecord)
            /// At one position a card goes first, then a rename, then a membership, as on the web.
            var rank: Int {
                switch self {
                case .gap: -1
                case .thread: 0
                case .rename: 1
                case .membership: 2
                }
            }
        }
        let gaps = holes(in: roomID).map { ($0.lower, Event.gap($0)) }
        let threads = threadIDs(in: roomID).compactMap { id in (LogID(id) ?? store.room(id)?.logID).map { ($0, Event.thread(id)) } }
        let renames = store.renames(of: roomID).map { ($0.logID, Event.rename($0)) }
        let memberships = store.membershipLog(of: roomID).filter { !$0.isBaseline }.map { ($0.logID, Event.membership($0)) }
        let events = (gaps + threads + renames + memberships).sorted { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1.rank < $1.1.rank) }

        var items: [TimelineItem] = []
        var previous: MessageSnapshot?
        var day: Date?
        var run: [MembershipRecord] = []
        var runDay: Date?
        func date(_ id: LogID) -> Date { Date(timeIntervalSince1970: (Double(id.text) ?? 0) / 1000) }
        // The calendar is asked once per day, not once per message: a room's messages come in
        // order, so a date inside the day last asked about starts that day.
        var within: Range<Date>?
        func startOfDay(_ date: Date) -> Date {
            if let within, within.contains(date) { return within.lowerBound }
            let start = calendar.startOfDay(for: date)
            within = calendar.date(byAdding: .day, value: 1, to: start).map { start ..< $0 }
            return start
        }
        func push(day start: Date) {
            guard start != day else { return }
            closeRun()
            items.append(.day(start))
            day = start
            previous = nil
        }
        func closeRun() {
            guard let first = run.first, let last = run.last, let start = runDay else { return }
            let net = MembershipLines.net(run)
            run = []
            guard !net.joined.isEmpty || !net.left.isEmpty else { return }
            push(day: start)
            items.append(.members(MembershipLine(firstLogID: first.logID, lastLogID: last.logID, joined: net.joined, left: net.left)))
            previous = nil
        }
        var pending = events[...]
        func pushGap(before: LogID?) {
            while let (position, event) = pending.first, before.map({ position < $0 }) ?? true {
                pending.removeFirst()
                let start = startOfDay(date(position))
                switch event {
                case .membership(let record):
                    if !run.isEmpty, runDay != start { closeRun() }
                    if run.isEmpty { runDay = start }
                    run.append(record)
                case .rename(let rename):
                    closeRun()
                    push(day: start)
                    items.append(.renamed(rename))
                    previous = nil
                case .thread(let id):
                    closeRun()
                    push(day: start)
                    items.append(.thread(roomID: id))
                    previous = nil
                case .gap(let hole):
                    closeRun()
                    items.append(.gap(hole))
                    previous = nil
                    day = nil
                }
            }
        }
        let queued = outbox.filter { $0.message?.roomID == roomID }
        // A sent message's row is the outbox item's, keyed by its `message_id`, until the room leaves the screen.
        let handoffs = Dictionary(queued.compactMap { item in item.sentID.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
        func continues(_ message: MessageSnapshot) -> Bool {
            previous.map { $0.from.userID == message.from.userID && message.date.timeIntervalSince($0.date) < 300 } ?? false
        }
        for message in timeline(roomID) {
            pushGap(before: message.messageID)
            closeRun()
            push(day: startOfDay(message.date))
            if message.messageID == lineBefore {
                items.append(.unreadLine)
                previous = nil
            }
            items.append(.message(message, continues: continues(message), pending: handoffs[message.messageID]))
            previous = message
        }
        pushGap(before: nil)
        closeRun()
        // Queued messages the server has not shown yet, as this device reads them, last.
        let sender = you ?? UserObject(["user_id": .string(queued.first?.userID ?? "you")])
        let commands = server?.has("command") == true
        for item in queued where item.sentID.map({ store.message($0) == nil }) ?? true {
            guard let sender, let message = item.snapshot(from: sender, commands: commands) else { continue }
            push(day: startOfDay(message.date))
            items.append(.message(message, continues: continues(message), pending: item))
            previous = message
        }
        return items
    }

    /// A join and leave line as the timeline says it, each user named as rows name them.
    public func words(_ line: MembershipLine) -> (text: String, full: String?) {
        MembershipLines.summary(joined: line.joined.map(displayName(for:)), left: line.left.map(displayName(for:)))
    }

    public func threadIDs(in roomID: String) -> [String] {
        store.roomIDs.filter { store.room($0)?.parentRoomID == roomID }
    }

    /// Unread messages from others that mention this user.
    public func mentionCount(in roomID: String) -> Int {
        guard let you else { return 0 }
        let read = readThrough(roomID)
        return timeline(roomID).count { message in
            !isYou(message.from.userID) && message.mentions(you.userID) && read.map { $0 < message.messageID } ?? true
        }
    }

    public func isPrivate(_ roomID: String) -> Bool { store.room(roomID)?.isPrivate == true }

    public func roomDescription(_ roomID: String) -> String? {
        store.room(roomID)?.description?.stringValue.flatMap { $0.isEmpty ? nil : TextDirection.withoutOverrides($0) }
    }

    /// The people in a room as apron-web's member list sections them: by status (online, idle,
    /// do not disturb, unknown, offline, then none), by name within each; Online is everyone not
    /// offline, no status included, then Offline. Without presence (no capability `status`, or
    /// no member with a status) one Members section, which shows no heading. Empty ones go.
    public func memberSections(_ roomID: String) -> [MemberSection] {
        let people = (store.members(of: roomID) ?? []).map { users.user($0.userID).flatMap(UserObject.init) ?? $0 }
            .sorted { a, b in
                switch displayName(for: a).localizedCaseInsensitiveCompare(displayName(for: b)) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: codePointLess(a.userID, b.userID)
                }
            }
        let shown = people.map { (person: $0, presence: presence(of: $0.userID)) }
        guard server?.has("status") == true, shown.contains(where: { $0.presence != nil }) else {
            return people.isEmpty ? [] : [MemberSection(key: .members, people: people)]
        }
        let ranked = shown.enumerated().sorted { a, b in
            let (left, right) = (MemberSection.rank(a.element.presence), MemberSection.rank(b.element.presence))
            return left != right ? left < right : a.offset < b.offset
        }.map(\.element)
        return [
            MemberSection(key: .online, people: ranked.filter { $0.presence != .offline }.map(\.person)),
            MemberSection(key: .offline, people: ranked.filter { $0.presence == .offline }.map(\.person)),
        ].filter { !$0.people.isEmpty }
    }

    /// How many members the room has, as the member list's heading counts them: the server's
    /// `member_count` when it truncated the listing, else those listed. Nil while unknown.
    public func memberTotal(_ roomID: String) -> Int? {
        guard let listed = store.members(of: roomID)?.count else { return nil }
        return max(store.memberCount(of: roomID) ?? 0, listed)
    }

    /// The line over a truncated member list, as apron-web's: "Showing 3 of 240: the most
    /// recently active". Nil when the list is the whole room.
    public func memberListNote(_ roomID: String) -> String? {
        guard let listed = store.members(of: roomID)?.count, let count = store.memberCount(of: roomID), count > listed else { return nil }
        return "Showing \(listed) of \(count): the most recently active"
    }
}

/// A section of the member list, as apron-web's `memberSections` gives one.
public struct MemberSection: Hashable, Sendable {
    public enum Key: String, Hashable, Sendable { case online, offline, members }

    public let key: Key
    public let people: [UserObject]

    public var title: String {
        switch key {
        case .online: "Online"
        case .offline: "Offline"
        case .members: "Members"
        }
    }

    /// apron-web's `byStatus` order; your own invisible reads as offline.
    static func rank(_ presence: Presence?) -> Int {
        switch presence {
        case .online: 0
        case .idle: 1
        case .dnd: 2
        case .unknown: 3
        case .offline: 4
        case nil: 5
        }
    }
}

extension MessageSnapshot {
    /// `message_id` is the creation time in milliseconds (§2.2).
    public var date: Date { Date(timeIntervalSince1970: (Double(messageID.text) ?? 0) / 1000) }

    /// `log_id == message_id` marks the creation (§2.2); a later snapshot is an edit or a move.
    /// A move carries `prev_room_id`, so it is not an edit.
    public var isEdited: Bool { logID != messageID && prevRoomID == nil }

    public var plainText: String { body?["text"]?.stringValue ?? "" }

    public var mentionIDs: [String] { body?["mentions"]?.arrayValue?.compactMap(\.stringValue) ?? [] }

    public func mentions(_ userID: String) -> Bool { mentionIDs.contains(userID) }
}

/// A user's shown status (§4.5.1): their object's `status`, `invisible` (your own, chosen) showing
/// as offline, and a value this client does not know as `unknown` (§4.5.2). No status, absent or
/// `""`, is none. The app gives each its own shape and color.
public enum Presence: String, Sendable {
    case online, idle, dnd, offline, unknown

    public init?(_ user: JSONValue?) {
        self.init(status: user?["status"]?.stringValue)
    }

    public init?(status: String?) {
        guard let status, !status.isEmpty else { return nil }
        self = Presence(rawValue: status) ?? (status == "invisible" ? .offline : .unknown)
    }

    public var label: String {
        switch self {
        case .online: "Online"
        case .idle: "Idle"
        case .dnd: "Do not disturb"
        case .offline: "Offline"
        case .unknown: "Unknown status"
        }
    }

    /// A status in words, as apron-web's ProfileCard says it: an unknown one with its value, and
    /// your own invisible as how others see you. Nil for no status.
    public static func words(_ status: String?, yours: Bool) -> String? {
        guard let presence = Presence(status: status) else { return nil }
        if yours, status == "invisible" { return "Invisible · others see you as offline" }
        return presence == .unknown ? "Unknown status: \(status ?? "")" : presence.label
    }
}

extension ServerSession {
    /// Someone's shown status; for you, your chosen one (§4.5.2).
    public func presence(of userID: String) -> Presence? {
        isYou(userID) ? Presence(status: chosenStatus) : Presence(users.user(userID))
    }
}

/// Where a row that mentions you meets its neighbor in one highlight, as apron-web's joined
/// mention runs (#210): one sender's grouped messages that both mention you share their edge.
public struct MentionJoin: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let above = MentionJoin(rawValue: 1 << 0)
    public static let below = MentionJoin(rawValue: 1 << 1)
}

extension ServerSession {
    /// The message mentions you: `body.mentions` lists you, and someone else sent it (#181).
    public func mentionsYou(_ message: MessageSnapshot) -> Bool {
        you.map { message.mentions($0.userID) && message.from.userID != $0.userID } ?? false
    }

    /// Each joined row's joins, by item id: a message that mentions you and the next item, a
    /// message continuing its sender's run that mentions you too. As the web's `+` and `:has(+)`,
    /// only adjacent rows join, so a New line between them keeps them apart.
    public func mentionJoins(_ items: [TimelineItem]) -> [String: MentionJoin] {
        var joins: [String: MentionJoin] = [:]
        for (upper, lower) in zip(items, items.dropFirst()) {
            guard case .message(let first, _, _) = upper, case .message(let second, true, _) = lower,
                  mentionsYou(second), mentionsYou(first) else { continue }
            joins[upper.id, default: []].insert(.below)
            joins[lower.id, default: []].insert(.above)
        }
        return joins
    }
}

/// An image upload in a room, as the media viewer pages through them.
public struct MediaItem: Identifiable, Hashable, Sendable {
    public let id: String
    /// What the viewer shows: `og.image`.
    public let media: URL
    /// The file itself, the embed's `url`, for Open Original.
    public let original: URL?
    public let name: String
    public let alt: String?
    public let sender: String
    public let date: Date

    /// A message's embed by position, stable across snapshots of the message.
    public static func id(_ message: MessageSnapshot, _ index: Int) -> String { "\(message.messageID.text)#\(index)" }
}

extension ServerSession {
    /// Every loadable image upload in a room, oldest first, as the web's viewer pages them.
    public func mediaItems(in roomID: String) -> [MediaItem] {
        let gate = mediaGate
        return timeline(roomID).flatMap { message in
            message.embedList.enumerated().compactMap { index, embed -> MediaItem? in
                guard case .image(let image) = embed.upload, gate.allows(image.url) else { return nil }
                return MediaItem(id: MediaItem.id(message, index), media: image.url,
                                 original: embed.url.flatMap { gate.allows($0) ? $0 : nil },
                                 name: embed.name ?? "Image", alt: image.alt, sender: displayName(for: message.from), date: message.date)
            }
        }
    }

    /// Whether showing this message needs the custom emoji catalog: its text could hold a key, or
    /// a reaction is one.
    public func needsEmojiCatalog(_ message: MessageSnapshot) -> Bool {
        guard server?.emojiCatalogURL != nil, emojiCatalog == nil else { return false }
        return EmojiKeys.mayHaveKeys(message.plainText)
            || (store.reactions(on: message.messageID) ?? []).contains { !ReactionEntry.isEmojiSequence($0.emoji) }
    }

    /// Fetches the catalog when the text could hold a key.
    public func loadEmojiCatalog(for text: String?) async {
        if let text, EmojiKeys.mayHaveKeys(text) { await loadEmojiCatalog() }
    }
}
