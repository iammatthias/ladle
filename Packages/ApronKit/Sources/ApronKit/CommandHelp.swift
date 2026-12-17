import Foundation

/// The commands a server's `/help` lists for this user. No server describes its commands in the
/// `server` frame; apron-server-cloudflare and apron-server-rust answer `/help` with a `~private`
/// markdown notice holding one line per command the user may run, `` - `<usage>`: <summary> ``.
/// This is the one reader of that text: a server with `ext:command_list` lists its commands as
/// data instead (`CommandList`).
public struct CommandHelp: Hashable, Sendable {
    public var commands: [ServerCommand]

    /// The list in a `~private` notice, or nil for any other notice.
    public init?(notice: Notice) {
        guard notice.from.userID == "~private", let text = notice.body?["text"]?.stringValue else { return nil }
        self.init(text: text)
    }

    /// The list in a `/help` text, or nil unless every line is one command.
    public init?(text: String) {
        var commands: [ServerCommand] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let command = Self.command(in: line) else { return nil }
            commands.append(command)
        }
        guard !commands.isEmpty else { return nil }
        self.commands = commands
    }

    /// `` - `/name args`: summary ``
    private static func command(in line: String) -> ServerCommand? {
        guard line.hasPrefix("- `/") else { return nil }
        let rest = line.dropFirst(2)
        guard let close = rest.dropFirst().firstIndex(of: "`") else { return nil }
        let usage = rest[rest.index(after: rest.startIndex) ..< close].dropFirst()
        let after = rest[rest.index(after: close)...]
        guard after.hasPrefix(":") else { return nil }
        let summary = after.dropFirst().trimmingCharacters(in: .whitespaces)
        let name = usage.prefix { !$0.isWhitespace }
        let hint = usage.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !summary.isEmpty else { return nil }
        return ServerCommand(name: String(name), hint: hint.isEmpty ? nil : hint, description: summary)
    }
}
