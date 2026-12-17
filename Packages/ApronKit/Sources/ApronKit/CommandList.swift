import Foundation

/// A field of a `command` request besides `body.text` that a command uses or requires
/// (`ext:command_list` `uses` and `requires`).
public enum CommandField: String, Hashable, Sendable, CaseIterable {
    case roomID = "room_id"
    case replyTo = "reply_to"
    case mentions = "body.mentions"
    case embeds = "body.embeds"

    /// The field's word in "Required: …"; `room_id` has none, since every command goes with the
    /// room it is written in.
    var requiredWord: String? {
        switch self {
        case .roomID: nil
        case .replyTo: "reply"
        case .mentions: "mention"
        case .embeds: "attachment"
        }
    }
}

/// Who may use a command, for display only (`ext:command_list` Groups), widest first.
public enum CommandGroup: String, Hashable, Sendable, CaseIterable {
    case all, guest, member, room, role, admin

    public var heading: String {
        switch self {
        case .all: "Everyone"
        case .guest: "Guests"
        case .member: "Members"
        case .room: "Room owners"
        case .role: "Roles"
        case .admin: "Admins"
        }
    }
}

/// One command (§4.1): a server's, from `ext:command_list` or its `/help`, or one Ladle handles
/// itself (`isOwn`).
public struct ServerCommand: Hashable, Sendable {
    /// The words after `/`, one space apart, such as `kick` or `emoji add`. Case-sensitive.
    public var name: String
    /// The text after the name, as written, such as `@user [<reason>]`.
    public var hint: String?
    /// What it does, plain text.
    public var description: String?
    public var uses: Set<CommandField>
    /// Each also in `uses`.
    public var requires: Set<CommandField>
    public var group: CommandGroup?
    public var isOwn: Bool

    public init(name: String, hint: String? = nil, description: String? = nil, uses: Set<CommandField> = [], requires: Set<CommandField> = [],
                group: CommandGroup? = nil, isOwn: Bool = false) {
        self.name = name
        self.hint = hint
        self.description = description
        self.requires = requires
        self.uses = uses.union(requires)
        self.group = group
        self.isOwn = isOwn
    }

    /// `/name hint`, as typed.
    public var usage: String { "/" + name + (hint.map { " " + $0 } ?? "") }

    public var firstWord: Substring { name.prefix { $0 != " " } }

    /// "Required: reply, attachment", or nil when it requires nothing besides its room.
    public var requiredLabel: String? {
        let words = CommandField.allCases.filter(requires.contains).compactMap(\.requiredWord)
        return words.isEmpty ? nil : "Required: " + words.joined(separator: ", ")
    }

    /// It acts on the room it is sent in.
    public var actsInRoom: Bool { uses.contains(.roomID) }
}

/// An `ext:command_list` result, read as apron-web reads it: an entry without a `name`, with a
/// name listed before, or one starting with `/` is left out; a field of `uses` or `requires`, or
/// a `group`, this client doesn't know is ignored; a field of the wrong type takes its default.
/// At most 500 commands, names of up to 100 characters, descriptions and hints cut to 500, on
/// one line without bidi overrides.
public enum CommandList {
    static let most = 500
    static let longestName = 100
    static let longestText = 500

    /// The commands in the server's order, or nil for a result that has no `commands` array.
    public static func commands(in result: JSONValue) -> [ServerCommand]? {
        guard let entries = result["commands"]?.arrayValue else { return nil }
        var seen = Set<String>()
        var commands: [ServerCommand] = []
        for entry in entries {
            guard let name = entry["name"]?.stringValue, !name.isEmpty, !name.hasPrefix("/"), name.count <= longestName,
                  name.split(separator: " ", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }),
                  seen.insert(name).inserted else { continue }
            let fields = { (key: String) in Set((entry[key]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(CommandField.init) }) }
            commands.append(ServerCommand(name: name, hint: text(entry["hint"]), description: text(entry["description"]),
                                          uses: fields("uses"), requires: fields("requires"),
                                          group: entry["group"]?.stringValue.flatMap(CommandGroup.init)))
            if commands.count == most { break }
        }
        return commands
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard let value = value?.stringValue else { return nil }
        let line = TextDirection.withoutOverrides(value).unicodeScalars
            .map { $0.properties.generalCategory == .control ? " " : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > longestText ? String(line.prefix(longestText - 1)) + "…" : line
    }
}

/// A row of the composer's `/` list: a command, or a first word whose forms it collects, such as
/// `emoji` for `emoji add` and `emoji remove`.
public struct CommandRow: Hashable, Sendable {
    public var command: ServerCommand
    /// The words after the first of the commands this row collects, such as `add` and `remove`.
    public var forms: [String]
}

/// What the composer offers as a command is typed, as apron-web's (#298): exact, case-sensitive
/// names throughout.
public enum CommandOffer {
    /// The text after `/` while it can still be a command's name: not `//`, and on one line.
    public static func typed(in draft: String) -> String? {
        guard draft.hasPrefix("/"), !draft.hasPrefix("//"), !draft.contains(where: \.isNewline) else { return nil }
        return String(draft.dropFirst())
    }

    /// The command the draft names: the longest name all of whose words start it, exactly.
    public static func named(in draft: String, commands: [ServerCommand]) -> ServerCommand? {
        guard draft.hasPrefix("/"), !draft.hasPrefix("//") else { return nil }
        let words = draft.dropFirst().split(whereSeparator: \.isWhitespace)
        return commands
            .filter { command in
                let name = command.name.split(separator: " ")
                return name.count <= words.count && zip(name, words).allSatisfy(==)
            }
            .max { $0.name.count < $1.name.count }
    }

    /// The `/` list for `typed`. One word being typed: each first word it starts, once, as the
    /// command of that name or as the words of its forms. A word and a space typed: the command
    /// they name and every form they start, which the next word narrows; nothing once no name is
    /// left to complete, where the command's card shows instead. A command that requires
    /// `reply_to` only while `replying`; while replying, those that use `reply_to` first, and
    /// with `files`, those that use `body.embeds`.
    public static func rows(_ typed: String, commands: [ServerCommand], replying: Bool, files: Bool) -> [CommandRow] {
        let offered = commands.filter { replying || !$0.requires.contains(.replyTo) }
        let ranked = offered.enumerated().sorted { a, b in
            let rank = { (command: ServerCommand) in
                (replying && command.uses.contains(.replyTo) ? 0 : 1) + (files && command.uses.contains(.embeds) ? 0 : 2)
            }
            return (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
        if !typed.contains(" ") {
            var rows: [CommandRow] = []
            var firstWords: [Substring] = []
            for command in ranked where command.name.hasPrefix(typed) && !firstWords.contains(command.firstWord) {
                firstWords.append(command.firstWord)
                let word = command.firstWord
                let family = ranked.filter { $0.firstWord == word }
                let forms = family.filter { $0.name != String(word) }.map { String($0.name.dropFirst(word.count + 1)) }
                let named = family.first { $0.name == String(word) } ?? ServerCommand(name: String(word), isOwn: command.isOwn)
                rows.append(CommandRow(command: named, forms: forms))
            }
            return rows
        }
        let completes = ranked.contains { $0.name.hasPrefix(typed) && $0.name.count > typed.count }
        guard completes else { return [] }
        let words = typed.trimmingCharacters(in: .whitespaces)
        return ranked.filter { $0.name.hasPrefix(typed) || (typed.hasSuffix(" ") && $0.name == words) }
            .map { CommandRow(command: $0, forms: []) }
    }
}

/// The command reference `/help` opens where the server lists its commands: a section per group,
/// widest first, then the server's commands in no group it knows, then Ladle's own.
public struct CommandReference: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var command: ServerCommand
        /// One of Ladle's own that the server's of the same name takes the place of.
        public var replaced: Bool
    }

    public struct Section: Hashable, Sendable {
        public var heading: String
        public var entries: [Entry]
    }

    public var sections: [Section]

    /// `listed`: the server's list came as data, so its names take the place of Ladle's own.
    public init(server: [ServerCommand], own: [ServerCommand], listed: Bool = true) {
        var sections = CommandGroup.allCases.map { group in
            Section(heading: group.heading, entries: server.filter { $0.group == group }.map { Entry(command: $0, replaced: false) })
        }
        let ungrouped = server.filter { $0.group == nil }
        sections.append(Section(heading: ungrouped.count == server.count ? "Server" : "Other",
                                entries: ungrouped.map { Entry(command: $0, replaced: false) }))
        let names = listed ? Set(server.map(\.name)) : []
        sections.append(Section(heading: "Built into the client", entries: own.map { Entry(command: $0, replaced: names.contains($0.name)) }))
        self.sections = sections.filter { !$0.entries.isEmpty }
    }
}

/// The server's commands for one user: listed as data (`ext:command_list`), or read from its
/// `/help` notice.
public struct ServerCommands: Hashable, Sendable {
    public var commands: [ServerCommand]
    /// From `ext:command_list`: names exact, and a name listed is the server's.
    public var listed: Bool
}

extension ServerSession {
    /// The commands Ladle handles itself, as `ComposerAction` reads them, where the server allows
    /// them: `/nick` with `command`, `/join`, `/leave`, `/topic` with `rooms`, `/kick` and
    /// `/invite` while the server takes member changes, and `/live` with `embed:append`.
    public var ownCommands: [ServerCommand] {
        var own: [ServerCommand] = []
        let command = server?.has("command") == true, rooms = command && server?.has("rooms") == true
        if command { own.append(ServerCommand(name: "nick", hint: "<name>", description: "Change your display name", isOwn: true)) }
        if rooms {
            own.append(ServerCommand(name: "join", hint: "#room", description: "Join a room by its ID or title", isOwn: true))
            own.append(ServerCommand(name: "leave", hint: "[#room]", description: "Leave this room, or the room named", uses: [.roomID], isOwn: true))
            own.append(ServerCommand(name: "topic", hint: "<text>", description: "Set this room's description", uses: [.roomID], requires: [.roomID], isOwn: true))
            if !memberChangesUnsupported {
                own.append(ServerCommand(name: "kick", hint: "@user", description: "Remove someone from this room", uses: [.roomID, .mentions],
                                         requires: [.roomID], isOwn: true))
                own.append(ServerCommand(name: "invite", hint: "@user", description: "Add someone to this room", uses: [.roomID, .mentions],
                                         requires: [.roomID], isOwn: true))
            }
        }
        if canTypeLive { own.append(ServerCommand(name: "live", description: "Type your next message live, as others watch", isOwn: true)) }
        return own
    }

    /// What the composer offers as a command is typed: the server's, then Ladle's own that no
    /// command the server lists by the same name takes the place of.
    public var offeredCommands: [ServerCommand] {
        let server = commands?.commands ?? []
        let listed = commands?.listed == true ? Set(server.map(\.name)) : []
        return server + ownCommands.filter { !listed.contains($0.name) }
    }

    /// The command reference: the server's commands as known, and Ladle's own.
    public var commandReference: CommandReference {
        CommandReference(server: commands?.commands ?? [], own: ownCommands, listed: commands?.listed == true)
    }

    /// Whether `/help` alone opens the reference rather than going to the server: only once the
    /// server's list is known. Any other `/help` always goes.
    public func opensReference(_ text: String) -> Bool {
        commands?.listed == true && text.trimmingCharacters(in: .whitespacesAndNewlines) == "/help"
    }
}
