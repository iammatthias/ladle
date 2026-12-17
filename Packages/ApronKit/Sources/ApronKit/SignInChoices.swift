import Foundation

/// One way a server's external sign-in goes (`ext:auth_external`): `id` for the begin's
/// `prefer`, `label` to show.
public struct ExternalOption: Hashable, Sendable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// One choice on the Connect sheet, as apron-web's sign-in choices: a scheme by the server's
/// label for it (§3.2) or Ladle's own name, or one way the server's external sign-in goes
/// (`ext:auth_external`) by that way's label.
public struct SignInChoice: Hashable, Identifiable, Sendable {
    public var method: ConnectForm.Method
    /// The `ext:auth_external` option this choice begins with; nil for every other choice.
    public var externalOption: String?
    public var label: String

    public init(method: ConnectForm.Method, externalOption: String? = nil, label: String) {
        self.method = method
        self.externalOption = externalOption
        self.label = label
    }

    public var id: String { externalOption.map { "external:" + $0 } ?? method.scheme }

    /// Whether the stacked picker marks it External: an external way by a name of its own,
    /// such as "Bluesky", but not one whose name says so already (apron-web #346).
    public var markedExternal: Bool {
        method == .external && label.range(of: #"^external\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    }
}

extension ServerInfo {
    /// The most `ext:auth_external` ways shown, as apron-web's `MAX_EXTERNAL_OPTIONS`.
    public static let maxExternalOptions = 16

    /// The ways the server's `external` goes, in its order, where it advertises
    /// `ext:auth_external` and lists two or more, as apron-web's `externalOptions`: each id at
    /// most 64 bytes, the first of a repeated one kept, each label cleaned as a scheme's label.
    public var externalOptions: [ExternalOption]? {
        guard has("ext:auth_external"), let listed = ext?["auth_external"]?["options"]?.arrayValue else { return nil }
        var options: [ExternalOption] = []
        for option in listed {
            if options.count == Self.maxExternalOptions { break }
            guard let id = option["id"]?.stringValue, !id.isEmpty, id.utf8.count <= 64, !options.contains(where: { $0.id == id }),
                  let label = option["label"]?.stringValue.flatMap(Self.label)
            else { continue }
            options.append(ExternalOption(id: id, label: label))
        }
        return options.count > 1 ? options : nil
    }

    /// A label as shown (§3.2: a short plain-text noun), as apron-web's `parseLabels`: whitespace
    /// runs as one space, no control characters or bidi overrides, at most 64 characters. Nil
    /// when nothing is left.
    static func label(_ text: String) -> String? {
        let scalars = text.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar.properties.isWhitespace ? " " : scalar
        }.filter { scalar in
            !(0x00 ... 0x1F).contains(scalar.value) && !(0x7F ... 0x9F).contains(scalar.value) && !(0x202A ... 0x202E).contains(scalar.value)
        }
        let collapsed = String(String.UnicodeScalarView(scalars)).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let capped = String(collapsed.prefix(64)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? nil : capped
    }

    static func labels(_ value: JSONValue?) -> [String: String] {
        guard let object = value?.objectValue else { return [:] }
        return object.reduce(into: [:]) { labels, entry in
            if let label = entry.value.stringValue.flatMap(Self.label) { labels[entry.key] = label }
        }
    }
}

extension ConnectForm {
    /// What each method is called where the user picks one, as apron-web's `schemeName`: the
    /// server's label (§3.2), else Ladle's own name. `external` without a label goes by `host`,
    /// the server whose page it opens, since "External" says nothing about where you go.
    public static func name(of method: Method, labels: [String: String], host: String?) -> String {
        if let label = labels[method.scheme] { return label }
        if method == .external { return host.flatMap { $0.isEmpty ? nil : $0 } ?? "External sign-in" }
        return method.rawValue
    }

    /// The choices the sheet shows (`methods(offered:)`), as apron-web's `expandExternal`:
    /// `external` as each of the server's ways where it lists them, leaving out a way named as
    /// another choice is, since two choices of one name can't be told apart.
    public static func choices(offered server: ServerInfo?, host: String?) -> [SignInChoice] {
        let labels = server?.labels ?? [:]
        let named = methods(offered: server).map { SignInChoice(method: $0, label: name(of: $0, labels: labels, host: host)) }
        guard let options = server?.externalOptions, named.contains(where: { $0.method == .external }) else { return named }
        let taken = Set(named.filter { $0.method != .external }.map { $0.label.lowercased() })
        let shown = options.filter { !taken.contains($0.label.lowercased()) }
        guard !shown.isEmpty else { return named }
        return named.flatMap { choice in
            choice.method == .external ? shown.map { SignInChoice(method: .external, externalOption: $0.id, label: $0.label) } : [choice]
        }
    }

    /// The choice the form is on, among `choices`: its method, and for `external` the way picked,
    /// else the first.
    public func choice(in choices: [SignInChoice]) -> SignInChoice? {
        let ways = choices.filter { $0.method == method }
        return ways.first { $0.externalOption == externalOption } ?? ways.first
    }

    public mutating func choose(_ choice: SignInChoice) {
        method = choice.method
        externalOption = choice.externalOption
    }
}
