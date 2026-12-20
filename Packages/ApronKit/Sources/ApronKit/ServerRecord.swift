import Foundation
import Synchronization

/// One account on one server: a server with several accounts (you and a bot, a guest and an
/// account) has a record per account, each with its own `id`, session, token and files, so
/// `url` is shared between records and never a key. Persisted as JSON; holds no secrets. The
/// bearer token lives in the `TokenStore`, keyed by `id`.
///
/// Decoding supplies a default for every field added after `id` and `url`, so files saved by an
/// older build keep loading. Keep that promise when adding fields.
public struct ServerRecord: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The server's WebSocket endpoint, `ws(s)://host/ws`.
    public var url: URL
    public var label: String
    /// The origin the account's bearer token is bound to, sent as the WebSocket `Origin` header
    /// (§3.2.1, §4.10). Defaults to `https://<host>` of `url`; the user may edit it.
    public var origin: String
    /// The relying party ID for native passkeys, when this server is an associated domain.
    public var rpID: String?
    public var account: Account?
    /// When a passkey sign-in first worked on the server's passkey page here (§4.10.1), so the
    /// next one goes straight there (`ServerSession.passkeyPageRemembered`).
    public var passkeyPageSince: Date?
    /// Where a token saved under `id` may have come from.
    public var credential: Credential = .fromURL
    /// Whether an account ever signed in here: one that did keeps what it kept after signing out,
    /// so a new address never replaces it (`SessionStore.save`). A record saved before this field
    /// is taken to have.
    public var hasSignedIn: Bool

    /// Build 278 kept a record's id, and so its token, when its address was edited, and presented
    /// that token at the new address. A record without this field was saved by it or earlier.
    public enum Credential: String, Codable, Hashable, Sendable {
        /// Saved by build 278 or earlier; `SessionStore.load` settles it before any session starts.
        case unproven
        /// Its unproven token was deleted on update: the sign-in screen says why, until a sign-in.
        case signInAgain
        /// Any token under `id` came from `url`.
        case fromURL
    }

    public struct Account: Codable, Hashable, Sendable {
        public var userID: String
        public var name: String?
        /// How this account signed in: an `auth` scheme, such as `token`, `email` or `webauthn`,
        /// or `link` for a confirmed sign-in link, which doesn't say which.
        public var scheme: String
        /// The ways back in added to the account on this device since (`webauthn`, `email`,
        /// `external`), for the "add a sign-in" nudge (§3.2.1).
        public var added: [String]

        public init(userID: String, name: String? = nil, scheme: String, added: [String] = []) {
            self.userID = userID
            self.name = name
            self.scheme = scheme
            self.added = added
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            userID = try container.decode(String.self, forKey: .userID)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            scheme = try container.decode(String.self, forKey: .scheme)
            added = try container.decodeIfPresent([String].self, forKey: .added) ?? []
        }

        /// How it signed in, then what was added.
        public var methods: [String] { [scheme] + added }
    }

    public init(id: UUID = UUID(), url: URL, label: String? = nil, origin: String? = nil, rpID: String? = nil, account: Account? = nil) {
        self.id = id
        self.url = url
        self.label = label ?? Self.defaultLabel(for: url)
        self.origin = origin ?? Self.defaultOrigin(for: url)
        self.rpID = rpID
        self.account = account
        hasSignedIn = account != nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        url = try container.decode(URL.self, forKey: .url)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? Self.defaultLabel(for: url)
        origin = try container.decodeIfPresent(String.self, forKey: .origin) ?? Self.defaultOrigin(for: url)
        rpID = try container.decodeIfPresent(String.self, forKey: .rpID)
        account = try container.decodeIfPresent(Account.self, forKey: .account)
        passkeyPageSince = try container.decodeIfPresent(Date.self, forKey: .passkeyPageSince)
        credential = try container.decodeIfPresent(Credential.self, forKey: .credential) ?? .unproven
        hasSignedIn = try container.decodeIfPresent(Bool.self, forKey: .hasSignedIn) ?? true
    }

    public static func defaultLabel(for url: URL) -> String {
        url.serverLabel.isEmpty ? url.absoluteString : url.serverLabel
    }

    /// Who this record is on its server, where several records share the server: the saved
    /// account's name, else its `@user_id`, a guest marked, or "Not signed in".
    public var accountLabel: String {
        guard let account else { return "Not signed in" }
        let name = account.name ?? "@" + account.userID
        return account.scheme == "guest" ? name + " (guest)" : name
    }

    /// `https://host`, with the port only when `url` names one.
    public static func defaultOrigin(for url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        return "https://" + host + (url.port.map { ":\($0)" } ?? "")
    }
}

extension URL {
    /// A server's address as people read it, as apron-web's `serverLabel` (#230): its host, with
    /// any port, and path, without the scheme or a trailing `/`. Many servers share a host under
    /// different paths, so `wss://scene.apron.chat/piper` is `scene.apron.chat/piper`. Empty for
    /// a URL without a host.
    public var serverLabel: String {
        guard let parts = URLComponents(url: self, resolvingAgainstBaseURL: false), let host = parts.host, !host.isEmpty else { return "" }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        return host + (parts.port.map { ":\($0)" } ?? "") + path
    }
}

/// `servers.json` in Application Support. Whole-file replace, written atomically.
public struct ServerStore: Sendable {
    /// Where every file of this device's state lives; `read-positions.json` sits beside `servers.json`.
    public let directory: URL
    public let fileURL: URL

    public init(directory: URL) {
        self.directory = directory
        fileURL = directory.appending(path: "servers.json")
    }

    /// `<Application Support>/Apron/servers.json`.
    public static func applicationSupport() throws -> ServerStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return ServerStore(directory: base.appending(path: "Apron", directoryHint: .isDirectory))
    }

    public func load() throws -> [ServerRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return [] }
        return try JSONDecoder().decode([ServerRecord].self, from: Data(contentsOf: fileURL))
    }

    public func save(_ records: [ServerRecord]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: fileURL, options: .atomic)
    }
}

/// Where bearer tokens live, keyed by server. The app's implementation is the Keychain; tests use
/// `InMemoryTokenStore`.
public protocol TokenStore: Sendable {
    func token(for serverID: UUID) throws -> String?
    /// Stores the token, or removes it when nil.
    func setToken(_ token: String?, for serverID: UUID) throws
}

public final class InMemoryTokenStore: TokenStore {
    private let tokens = Mutex<[UUID: String]>([:])

    public init() {}

    public func token(for serverID: UUID) throws -> String? {
        tokens.withLock { $0[serverID] }
    }

    public func setToken(_ token: String?, for serverID: UUID) throws {
        tokens.withLock { $0[serverID] = token }
    }
}
