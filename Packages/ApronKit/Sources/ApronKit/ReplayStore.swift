/// The client-side record stores (§2.3, wire/README.md "Records, replay, and the logical
/// projection"): one room record per `room_id`, one message snapshot per `message_id`, one
/// reaction set per `(message_id, user_id)`, one membership per `(room_id, user_id)`.
///
/// A record replaces the stored one only when its `log_id` is numerically greater, or when it is a
/// tombstone at an equal `log_id`. Source and arrival order never matter. A room record without
/// `log_id` always replaces. Replacement is whole. Messages are indexed by their current
/// `room_id`, so a move re-homes a message instead of duplicating it.
public struct ReplayStore: Sendable, Equatable {
    private var rooms: [String: RoomRecord] = [:]
    private var messages: [LogID: MessageSnapshot] = [:]
    /// `message_id`s currently homed in each room, in numeric order, kept so on every insert: a
    /// timeline reads a room's messages many times for each one that arrives.
    private var homes: [String: [LogID]] = [:]
    /// Per message, per `user_id`.
    private var reactions: [LogID: [String: ReactionSet]] = [:]
    private var members: [String: MemberState] = [:]
    /// Each room's retention floor (§4.3): the lowest `log_id` it still keeps. Never lowered.
    private var floors: [String: LogID] = [:]
    /// Every membership record seen, superseded or not, by room in `log_id` order: what the
    /// timeline's join and leave lines are read from (`MembershipRecord`).
    private var membershipLogs: [String: [MembershipRecord]] = [:]
    /// Every logged room record seen, superseded or not, by room and `log_id`: what renames are
    /// read from, and what a kept log or an export writes back.
    private var roomLogs: [String: [LogID: RoomRecord]] = [:]
    /// The newest `log_id` the server has said each room's log holds (`latest_log_id`). Never lowered.
    private var latest: [String: LogID] = [:]
    /// Each room's `member_count` from its latest `members` listing, when that was truncated.
    private var memberCounts: [String: Int] = [:]

    private struct MemberEntry: Hashable, Sendable {
        var user: UserObject
        var joined: Bool
        /// Absent for a member a complete list gave.
        var logID: LogID?
    }

    /// A room's member list: seeded from a complete `members` listing as of `asOf`, kept
    /// current by memberships above it.
    private struct MemberState: Hashable, Sendable {
        var asOf: LogID?
        var entries: [String: MemberEntry] = [:]
    }

    public init() {}

    // MARK: Install

    /// Installs every record in a frame's worth of records. Order within a frame is irrelevant
    /// under the replay rule, except that a room's member list is seeded with its record.
    public mutating func apply(_ records: Records) {
        for (record, delivery) in records.rooms {
            if let logID = record.logID, roomLogs[record.roomID]?[logID] == nil {
                roomLogs[record.roomID, default: [:]][logID] = record
            }
            put(room: record)
            if let latest = delivery.latestLogID { noteLatest(of: record.roomID, latest) }
            if let list = delivery.members {
                seedMembers(of: record.roomID, with: list, asOf: delivery.latestLogID)
                memberCounts[record.roomID] = delivery.memberCount
            }
        }
        for snapshot in records.messages { put(message: snapshot) }
        for snapshot in records.embedded { put(message: snapshot) }
        for set in records.reactions { put(reaction: set) }
        for membership in records.memberships {
            log(membership)
            put(membership: membership)
        }
    }

    /// Keeps a membership in its room's log at its `log_id`; a repeat is ignored.
    private mutating func log(_ membership: Membership) {
        var log = membershipLogs[membership.roomID] ?? []
        let index = log.firstIndex { membership.logID < $0.logID } ?? log.count
        let entry = MembershipRecord.Entry(user: membership.user, joined: membership.joined)
        if index > 0, log[index - 1].logID == membership.logID {
            guard !log[index - 1].entries.contains(where: { $0.user.userID == membership.user.userID }) else { return }
            log[index - 1].entries.append(entry)
        } else {
            log.insert(MembershipRecord(logID: membership.logID, entries: [entry]), at: index)
        }
        membershipLogs[membership.roomID] = log
    }

    /// Returns whether the record replaced the stored one.
    @discardableResult
    public mutating func put(room record: RoomRecord) -> Bool {
        if let current = rooms[record.roomID], let incoming = record.logID, let stored = current.logID, incoming <= stored {
            return false
        }
        rooms[record.roomID] = record
        return true
    }

    /// At an equal `log_id` a tombstone wins over content (§2.3, §4.4); a tombstone never loses
    /// to another tombstone at the same position.
    @discardableResult
    public mutating func put(message snapshot: MessageSnapshot) -> Bool {
        if let floor = floors[snapshot.roomID], snapshot.logID < floor { return false }
        if let current = messages[snapshot.messageID] {
            if snapshot.logID < current.logID { return false }
            if snapshot.logID == current.logID, !snapshot.isTombstone || current.isTombstone { return false }
            if current.roomID != snapshot.roomID { unhome(snapshot.messageID, from: current.roomID) }
        }
        messages[snapshot.messageID] = snapshot
        home(snapshot.messageID, in: snapshot.roomID)
        return true
    }

    @discardableResult
    public mutating func put(reaction set: ReactionSet) -> Bool {
        if let current = reactions[set.messageID]?[set.from.userID], set.logID <= current.logID { return false }
        reactions[set.messageID, default: [:]][set.from.userID] = set
        return true
    }

    /// A membership at or below the member list's position is already in the list (§4.2.1).
    @discardableResult
    public mutating func put(membership: Membership) -> Bool {
        var state = members[membership.roomID] ?? MemberState()
        if let asOf = state.asOf, membership.logID <= asOf { return false }
        if let current = state.entries[membership.user.userID]?.logID, membership.logID <= current { return false }
        state.entries[membership.user.userID] = MemberEntry(user: membership.user, joined: membership.joined, logID: membership.logID)
        members[membership.roomID] = state
        return true
    }

    /// The server removed the account and its records (§3.3.3, `user` with `new: {}`): its
    /// messages, reaction sets and memberships go, in every room.
    public mutating func forget(user userID: String) {
        for (id, snapshot) in messages where snapshot.from.userID == userID {
            messages[id] = nil
            unhome(id, from: snapshot.roomID)
            reactions[id] = nil
        }
        for id in reactions.keys { reactions[id]?[userID] = nil }
        for roomID in members.keys { members[roomID]?.entries[userID] = nil }
        for (roomID, log) in membershipLogs {
            membershipLogs[roomID] = log.compactMap { record in
                var record = record
                record.entries.removeAll { $0.user.userID == userID }
                return record.entries.isEmpty ? nil : record
            }
        }
    }

    /// Starts a room's member list from a complete `members` listing, current as of `asOf`.
    /// Memberships already received above `asOf` stay on top; without a position, the list
    /// replaces everything and every membership overrides it.
    public mutating func seedMembers(of roomID: String, with list: [UserObject], asOf: LogID?) {
        var state = MemberState(asOf: asOf)
        for user in list { state.entries[user.userID] = MemberEntry(user: user, joined: true) }
        if let asOf, let current = members[roomID] {
            for (userID, entry) in current.entries where entry.logID.map({ $0 > asOf }) == true {
                state.entries[userID] = entry
            }
        }
        members[roomID] = state
    }

    /// Raises a room's retention floor and drops the message snapshots below it with their
    /// reactions: the server has expired them (§4.3). A lower floor than the kept one is ignored,
    /// so pages that arrive out of order never bring expired history back.
    public mutating func raiseFloor(of roomID: String, to floor: LogID) {
        guard floors[roomID].map({ $0 < floor }) ?? true else { return }
        floors[roomID] = floor
        membershipLogs[roomID]?.removeAll { $0.logID < floor }
        for messageID in homes[roomID] ?? [] where messages[messageID]!.logID < floor {
            messages[messageID] = nil
            reactions[messageID] = nil
        }
        homes[roomID]?.removeAll { messages[$0] == nil }
        if homes[roomID]?.isEmpty == true { homes[roomID] = nil }
    }

    public func floor(of roomID: String) -> LogID? { floors[roomID] }

    /// Notes a room's `latest_log_id`, from a room record or a history page.
    public mutating func noteLatest(of roomID: String, _ logID: LogID) {
        if latest[roomID].map({ $0 < logID }) ?? true { latest[roomID] = logID }
    }

    /// The newest `log_id` the server has said the room's log holds, if it said.
    public func latestLogID(of roomID: String) -> LogID? { latest[roomID] }

    /// The least `log_id` of the room's records seen, superseded or not: how far back its known history goes.
    public func firstRecordLogID(of roomID: String) -> LogID? { roomLogs[roomID]?.keys.min() }

    /// The room's membership records, by `log_id`.
    public func membershipLog(of roomID: String) -> [MembershipRecord] { membershipLogs[roomID] ?? [] }

    /// The room's title changes, by `log_id`: each logged room record whose title differs from
    /// the one before it among those seen, as apron-web's `roomRenames`. History compaction may
    /// drop records, so a rename between two unseen ones is missed.
    public func renames(of roomID: String) -> [RoomRename] {
        let titles = (roomLogs[roomID] ?? [:]).map { (logID: $0.key, title: $0.value.title?.stringValue ?? "") }.sorted { $0.logID < $1.logID }
        return zip(titles, titles.dropFirst()).compactMap { previous, current in
            current.title == previous.title ? nil : RoomRename(logID: current.logID, title: current.title, previous: previous.title)
        }
    }

    /// The room's log as kept here, in `log_id` order: every logged room record seen, the
    /// messages homed in it, their reaction sets, and its membership records, each at its
    /// `log_id`. What the device pages older history from, and what a kept log writes.
    public func logEntries(of roomID: String) -> [LogEntry] {
        var entries: [LogEntry] = (roomLogs[roomID] ?? [:]).map { .room($0.value) }
        for snapshot in messages(in: roomID) {
            entries.append(.message(snapshot))
            for set in (reactions[snapshot.messageID] ?? [:]).values.sorted(by: { codePointLess($0.from.userID, $1.from.userID) }) {
                entries.append(.reaction(set))
            }
        }
        for record in membershipLogs[roomID] ?? [] {
            entries += record.entries.map { .membership(Membership(logID: record.logID, roomID: roomID, user: $0.user, joined: $0.joined)) }
        }
        return entries.sorted { $0.logID < $1.logID }
    }

    private mutating func home(_ messageID: LogID, in roomID: String) {
        var ids = homes[roomID] ?? []
        let at = ids.insertionIndex(of: messageID)
        if at == ids.endIndex || ids[at] != messageID { ids.insert(messageID, at: at) }
        homes[roomID] = ids
    }

    private mutating func unhome(_ messageID: LogID, from roomID: String) {
        guard var ids = homes[roomID] else { return }
        let at = ids.insertionIndex(of: messageID)
        if at < ids.endIndex, ids[at] == messageID { ids.remove(at: at) }
        homes[roomID] = ids.isEmpty ? nil : ids
    }

    // MARK: Read

    public func room(_ roomID: String) -> RoomRecord? { rooms[roomID] }

    public func message(_ messageID: LogID) -> MessageSnapshot? { messages[messageID] }

    /// Every message snapshot held, in any room, in numeric `message_id` order.
    public var allMessages: [MessageSnapshot] { messages.values.sorted { $0.messageID < $1.messageID } }

    /// Each user's reaction set on a message, by `user_id`.
    public func reactionSets(on messageID: LogID) -> [ReactionSet] {
        (reactions[messageID] ?? [:]).values.sorted { codePointLess($0.from.userID, $1.from.userID) }
    }

    /// Every room with a stored record, a message homed in it, or member state, in string order.
    public var roomIDs: [String] {
        Set(rooms.keys).union(homes.keys).union(members.keys).sorted(by: codePointLess)
    }

    /// Messages currently homed in the room, in numeric `message_id` order.
    public func messages(in roomID: String) -> [MessageSnapshot] {
        (homes[roomID] ?? []).map { messages[$0]! }
    }

    /// The room's members: the users whose latest membership is a join, each as the list or the
    /// winning membership gave them, sorted by `user_id`. Nil when nothing is known.
    public func members(of roomID: String) -> [UserObject]? {
        guard let state = members[roomID] else { return nil }
        return state.entries.values.filter(\.joined).map(\.user).sorted { codePointLess($0.userID, $1.userID) }
    }

    /// How many users have joined the room, when its latest listing was truncated
    /// (`member_count`, §4.2.1); nil after a complete one.
    public func memberCount(of roomID: String) -> Int? { memberCounts[roomID] }

    public struct ReactionSummary: Hashable, Sendable {
        /// The entry as compared (`ReactionEntry.key`): one per summary.
        public var key: String
        /// The entry as shown: its fully-qualified spelling where any user sent one.
        public var emoji: String
        /// In string order.
        public var userIDs: [String]
    }

    /// Reactions per entry across every user's set, entries that differ only in U+FE0F counted
    /// as one (§4.7), in code point order. Nil for a tombstone, an unloaded message, or a message
    /// without a non-empty set.
    /// `replacing` puts one user's set in place of the stored one, as a set queued on this device.
    public func reactions(on messageID: LogID, replacing own: (userID: String, emojis: [String])? = nil) -> [ReactionSummary]? {
        guard let snapshot = messages[messageID], !snapshot.isTombstone else { return nil }
        var sets = (reactions[messageID] ?? [:]).mapValues { (userID: $0.from.userID, emojis: $0.emojis) }
        if let own { sets[own.userID] = own }
        var summaries: [String: ReactionSummary] = [:]
        for set in sets.values {
            for emoji in set.emojis {
                let key = ReactionEntry.key(emoji)
                var summary = summaries[key] ?? ReactionSummary(key: key, emoji: emoji, userIDs: [])
                if emoji.unicodeScalars.count > summary.emoji.unicodeScalars.count { summary.emoji = emoji }
                summary.userIDs.append(set.userID)
                summaries[key] = summary
            }
        }
        if summaries.isEmpty { return nil }
        return summaries.values.sorted { codePointLess($0.key, $1.key) }.map { summary in
            var sorted = summary
            sorted.userIDs.sort(by: codePointLess)
            return sorted
        }
    }

    // MARK: Projection

    /// The README's logical projection, `{"rooms": [...]}`, for comparison against fixtures.
    public func projection() -> JSONValue {
        .object(["rooms": .array(roomIDs.map(projectRoom))])
    }

    private func projectRoom(_ roomID: String) -> JSONValue {
        var out: [String: JSONValue] = ["room_id": .string(roomID)]
        if let record = rooms[roomID] {
            out["log_id"] = record.logID?.json
            out["parent_room_id"] = record.parentRoomID.map(JSONValue.string)
            out["title"] = record.title
            out["description"] = record.description
            out["ext"] = record.ext
        }
        if let list = members(of: roomID) { out["members"] = .array(list.map(\.json)) }
        out["messages"] = .array(messages(in: roomID).map(projectMessage))
        return .object(out)
    }

    private func projectMessage(_ snapshot: MessageSnapshot) -> JSONValue {
        var out: [String: JSONValue] = [
            "message_id": snapshot.messageID.json,
            "log_id": snapshot.logID.json,
            "room_id": .string(snapshot.roomID),
            "from": snapshot.from.json,
        ]
        out["body"] = snapshot.body
        out["reply_to"] = snapshot.replyTo.map { .object(["message_id": $0.json]) }
        out["deleted"] = snapshot.deleted.map(JSONValue.bool)
        out["ext"] = snapshot.ext
        if let summaries = reactions(on: snapshot.messageID) {
            out["reactions"] = .array(summaries.map {
                .object(["emoji": .string($0.emoji), "user_ids": .array($0.userIDs.map(JSONValue.string))])
            })
        }
        return .object(out)
    }
}

extension Array where Element: Comparable {
    /// Where `value` goes to keep the array sorted: the first index whose element is not below it.
    func insertionIndex(of value: Element) -> Int {
        var low = startIndex, high = endIndex
        while low < high {
            let mid = (low + high) / 2
            if self[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
