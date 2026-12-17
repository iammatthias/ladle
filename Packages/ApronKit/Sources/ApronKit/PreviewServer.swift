import Foundation

/// An in-memory server that answers a session from a fixed script: the greeting, `auth`,
/// `room_list`, `history` by room, the user's read cursors as `activity` (§4.6), others' typing, and the
/// mutes in effect (§4.5). A `status` mute is echoed back before its `{}`, as servers do. A room's
/// unjoined threads are the script's `unjoinedThreads`. A `room_set` without a `room_id` creates
/// the room as asked, with you its one member, in a `room_update` before its result. Removing
/// someone else (`room_leave` with a `user_id`) is refused, as aprond refuses a member who did
/// not create the room, for the failed command shot. A page back in a room of `olderNeedsSignIn`
/// is refused `denied`, as aprond refuses a guest's. Every other request gets `{}`. A script's `welcome`
/// goes right after the greeting.
/// It never sends anything unasked, so a seeded session stays still.
public actor PreviewServer: FrameTransport {
    public struct Script: Sendable {
        public var greeting: JSONValue
        public var you: JSONValue
        /// `room_list` result: `joined` rooms and `users`.
        public var roomList: JSONValue
        /// `history` result per `room_id`.
        public var histories: [String: JSONValue]
        /// `read_message_id` per `room_id`.
        public var readCursors: [String: String]
        /// Notices (§3.5.3) sent after the `room_list` of joined rooms.
        public var notices: [JSONValue] = []
        /// Others' `activity` (§4.6), such as typing, sent after the notices.
        public var activities: [JSONValue] = []
        /// `reactions` broadcasts (§4.7) sent after the activities.
        public var reactions: [JSONValue] = []
        /// `status` params (§4.5 `mute`) in effect, sent after the `auth` result.
        public var statuses: [JSONValue] = []
        /// `room_list {parent_room_id, filter: not_joined}` results' `not_joined`, by parent.
        public var unjoinedThreads: [String: JSONValue] = [:]
        /// `room_list {filter: not_joined}` results' `not_joined`: Browse Rooms.
        public var unjoinedRooms: [JSONValue] = []
        /// A `~private` notice without `room_id` sent right after the greeting, before `auth`,
        /// as a server's welcome is (Appendix B.1).
        public var welcome: JSONValue?
        /// The `token` in the `auth` result; none, as for a guest who cannot resume.
        public var token: String? = "preview"
        /// Rooms whose older pages (`history` with `before` alone) are refused `denied`, as
        /// aprond refuses a guest's past `--limit.guest-history-depth`.
        public var olderNeedsSignIn: Set<String> = []
    }

    private let script: Script
    private var inbox: [String] = []
    private var reader: CheckedContinuation<String?, Never>?
    private var closed = false
    private var created = 0

    public init(script: Script) {
        self.script = script
    }

    public func connect() async throws {
        deliver(["method": "server", "params": script.greeting])
        if let welcome = script.welcome { deliver(["method": "message", "params": welcome]) }
    }

    public func send(_ text: String) async throws {
        if closed { throw FrameTransportError.closed }
        let request = try JSONValue(parsing: text)
        guard let id = request["id"] else { return }
        let params = request["params"]
        switch request["method"]?.stringValue {
        case "auth" where params?["token"]?.stringValue == Self.expiredToken:
            deliver(["id": id, "error": ["code": -32001, "message": "Your session expired. Sign in again."]])
        case "auth" where params?["scheme"]?.stringValue == "webauthn" && params?["step"]?.stringValue == "begin":
            deliver(["id": id, "result": [
                "challenge_id": "preview", "public_key": ["challenge": "AAEC", "rpId": "owner.example", "userVerification": "required"],
                "external": ["url": .string(Self.passkeyPage)],
            ]])
        case "auth" where params?["code"] == nil && params?["scheme"]?.stringValue == "external":
            deliver(["id": id, "result": ["external": ["url": .string(Self.signInPage)]]])
        case "auth" where params?["token"] == nil && params?["scheme"]?.stringValue == "email":
            deliver(["id": id, "result": [:]])
        case "auth":
            var result: [String: JSONValue] = ["you": script.you]
            if let token = script.token { result["token"] = .string(token) }
            deliver(["id": id, "result": .object(result)])
            for status in script.statuses { deliver(["method": "status", "params": status]) }
        case "room_list" where params?["parent_room_id"] != nil:
            deliver(["id": id, "result": ["not_joined": script.unjoinedThreads[params?["parent_room_id"]?.stringValue ?? ""] ?? []]])
        case "room_list" where params?["filter"]?.stringValue == "not_joined":
            deliver(["id": id, "result": ["not_joined": .array(script.unjoinedRooms)]])
        case "room_list":
            deliver(["id": id, "result": script.roomList])
            for (roomID, read) in script.readCursors.sorted(by: { codePointLess($0.key, $1.key) }) {
                deliver(["method": "activity", "params": [
                    "room_id": .string(roomID), "from": ["user_id": script.you["user_id"] ?? nil], "read_message_id": .string(read),
                ]])
            }
            for notice in script.notices { deliver(["method": "message", "params": notice]) }
            for activity in script.activities { deliver(["method": "activity", "params": activity]) }
            for reactions in script.reactions { deliver(["method": "reactions", "params": reactions]) }
        case "history" where params?["before"] != nil && params?["after"] == nil
            && script.olderNeedsSignIn.contains(params?["room_id"]?.stringValue ?? ""):
            deliver(["id": id, "error": ["code": -32001, "message": "Sign in to load older history"]])
        case "history":
            let roomID = params?["room_id"]?.stringValue ?? ""
            deliver(["id": id, "result": Self.page(of: script.histories[roomID] ?? ["messages": [], "more": false], params: params)])
        case "ext:command_list":
            deliver(["id": id, "result": ["commands": Self.commandList]])
        case "command" where params?["body"]?["text"]?.stringValue == "/help":
            deliver(["method": "message", "params": [
                "room_id": params?["room_id"] ?? "general", "from": ["user_id": "~private", "name": "System message to you"],
                "body": ["text": .string(Self.help), "format": "markdown"],
            ]])
            deliver(["id": id, "result": [:]])
        case "reactions" where params?["emojis"]?.arrayValue?.contains(.string(Self.slowReaction)) == true:
            deliver(["id": id, "error": ["code": -32002, "message": "Posting limit reached",
                                         "data": ["retry_after": 45, "ext": ["limits": "write"]]]])
        case "message" where params?["body"]?["embeds"]?.arrayValue?.contains(["kind": "append"]) == true:
            // `/live`: the message is broadcast with its live text's url as the write starts, a
            // minute before the fixtures' now. Each is the same message, so a renderer that starts
            // it again for another shot shows one.
            let messageID = PreviewFixtures.message(59)
            var message = params?.objectValue ?? [:]
            message["message_id"] = .string(messageID)
            message["log_id"] = .string(messageID)
            message["from"] = script.you
            var body = params?["body"]?.objectValue ?? [:]
            body["embeds"] = [["embed_id": "embed_live", "kind": "append", "url": .string(PreviewFixtures.liveTypingURL.absoluteString)]]
            message["body"] = .object(body)
            deliver(["method": "message", "params": .object(message)])
            deliver(["id": id, "result": ["message_id": .string(messageID), "embeds": [["embed_id": "embed_live", "kind": "append", "write_url": "https://home.example/write/live"]]]])
        case "message" where params?["body"]?["text"]?.stringValue == Self.heldText:
            break
        case "message" where params?["body"]?["text"]?.stringValue == Self.refusedText:
            deliver(["id": id, "error": ["code": -32003, "message": "Too large"]])
        case "message" where LimitScope.addsUpload("message", params):
            deliver(["id": id, "error": ["code": -32002, "message": "Daily upload limit reached",
                                         "data": ["retry_after": 7500, "ext": ["limits": "upload"]]]])
        case "room_set" where params?["room_id"] == nil:
            created += 1
            let roomID = "new_\(created)"
            var room = params?.objectValue ?? [:]
            room["room_id"] = .string(roomID)
            room["log_id"] = .string(String(9_000_000_000_000 + created))
            room["members"] = [["user_id": script.you["user_id"] ?? nil]]
            deliver(["method": "room_update", "params": ["joined": [.object(room)]]])
            deliver(["id": id, "result": ["room_id": .string(roomID)]])
        case "room_leave" where params?["user_id"] != nil:
            deliver(["id": id, "error": ["code": -32001,
                                         "message": "Only an admin, the room's creator, or a bot's owner, can remove someone else"]])
        case "status" where params?["mute"] != nil:
            deliver(["method": "status", "params": params ?? [:]])
            deliver(["id": id, "result": [:]])
        default:
            deliver(["id": id, "result": [:]])
        }
    }

    /// A saved token the server refuses, for a session held for its passkey.
    public static let expiredToken = "expired"
    /// The passkey page every passkey begin offers beside its options (§4.10.1).
    public static let passkeyPage = "https://owner.example/passkey?action=login"
    /// The external sign-in page every begin gets (§4.12.1).
    public static let signInPage = "https://owner.example/oauth/authorize"

    /// A reaction the server refuses as over its posting limit (45 s, `ext:limits` `write`), so a
    /// preview can show sending paused. Any new upload is refused for two hours (`upload`).
    public static let slowReaction = "⏳"

    /// A message the server never answers, so a preview can show one still sending, and one it
    /// refuses as too large, for a Not sent row.
    public static let heldText = "Uploading the whole batch, hold on"
    public static let refusedText = "This one the server turns down"

    /// What apron-server-rust's `/help` lists for an account with no roles.
    /// A scripted room's history within a request's bounds (§4.3.2): the script's result as
    /// written while it fits the page, the newest page; else, or with `after` or `before`, the
    /// records within the bounds, `limit` of them from the end the page starts at, and
    /// `first_log_id`, `last_log_id` and `more` as a server sets them. `latest_log_id` and
    /// `history_log_id` stay the script's.
    static func page(of result: JSONValue, params: JSONValue?) -> JSONValue {
        let after = LogID(params?["after"]), before = LogID(params?["before"])
        let limit = params?["limit"]?.intValue ?? 50
        guard var fields = result.objectValue,
              after != nil || before != nil || (fields["messages"]?.arrayValue?.count ?? 0) > limit else { return result }
        let kinds = ["rooms", "messages", "reactions", "memberships"]
        var records: [(logID: LogID, kind: String, value: JSONValue)] = []
        for kind in kinds {
            for value in fields[kind]?.arrayValue ?? [] {
                guard let logID = LogID(value["log_id"]) else { continue }
                if let after, logID < after { continue }
                if let before, logID > before { continue }
                records.append((logID, kind, value))
            }
        }
        records.sort { $0.logID < $1.logID }
        let more = records.count > limit
        if more { records = after != nil ? Array(records.prefix(limit)) : Array(records.suffix(limit)) }
        for kind in kinds { fields[kind] = .array(records.filter { $0.kind == kind }.map(\.value)) }
        fields["first_log_id"] = records.first?.logID.json
        fields["last_log_id"] = records.last?.logID.json
        fields["more"] = .bool(more)
        return .object(fields)
    }

    /// The commands as `ext:command_list` lists them for the home server's admin: forms of their
    /// own (`emoji add`, `server title`), and fields used and required.
    static let commandList: JSONValue = [
        ["name": "help", "group": "all", "description": "List the commands that you can use"],
        ["name": "embed-terminal", "group": "all", "description": "Get a link to stream a terminal into this room, such as a build",
         "hint": "[<title>]", "uses": ["room_id", "reply_to"], "requires": ["room_id"]],
        ["name": "avatar", "group": "member", "description": "Set your avatar from one attached image", "uses": ["body.embeds"], "requires": ["body.embeds"]],
        ["name": "invite-bot", "group": "member", "description": "Get a token that signs in as your bot; again, it replaces the token"],
        ["name": "invite-device", "group": "member", "description": "List, get or revoke tokens that sign in as you on another device",
         "hint": "list|add|remove [<id>]"],
        ["name": "passkeys", "group": "member", "description": "List your account's passkeys, or remove one of them", "hint": "[remove <n>]"],
        ["name": "emoji add", "group": "role", "description": "Add a custom emoji, or replace its image, from one attached image", "hint": ":<name>:",
         "uses": ["body.embeds"], "requires": ["body.embeds"]],
        ["name": "emoji remove", "group": "role", "description": "Remove a custom emoji", "hint": ":<name>:"],
        ["name": "server", "group": "admin", "description": "Show this server's title, description, and avatar"],
        ["name": "server title", "group": "admin", "description": "Set this server's title, or clear it", "hint": "[<text>]"],
    ]

    static let help = """
    - `/avatar`: with one image attached: set your avatar
    - `/help`: list the commands you can use here
    - `/invite-bot`: get a token that signs in as your bot, named after you; again, it replaces the token and renames the bot
    - `/invite-device list|add|remove [<id>]`: list, get or revoke tokens that sign in as you on another device
    - `/passkeys [remove <n>]`: list your account's passkeys, or remove one of them
    """

    public func receive() async throws -> String {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if closed { throw FrameTransportError.closed }
        guard let next = await withCheckedContinuation({ reader = $0 }) else { throw FrameTransportError.closed }
        return next
    }

    public func close() async {
        closed = true
        reader?.resume(returning: nil)
        reader = nil
    }

    private func deliver(_ frame: JSONValue) {
        let text = frame.serialized()
        if let reader {
            self.reader = nil
            reader.resume(returning: text)
        } else {
            inbox.append(text)
        }
    }
}
