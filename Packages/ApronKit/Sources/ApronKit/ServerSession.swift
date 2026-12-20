import Foundation
import Observation
import Synchronization

/// One server and its single account: the connection lifecycle, sign-in, the record stores, and
/// the chat operations. The app holds one per `ServerRecord`, in a `SessionStore`.
///
/// After `start()` it connects, presents the saved bearer token if there is one, and reconnects
/// with backoff when the connection drops. Every frame goes through `ReplayStore`, so the order
/// of live deliveries and history pages never matters (§2.3).
@MainActor
@Observable
public final class ServerSession {
    public enum Status: Hashable, Sendable {
        case offline
        case connecting
        /// Connected without an identity; `server` says which schemes sign in.
        case signedOut
        case signingIn
        case signedIn
        case reconnecting(attempt: Int, delay: Duration)
        /// No automatic reconnect until the user acts (§1.1).
        case stopped(Stop)
    }

    public enum Stop: Hashable, Sendable {
        /// The server sent `denied` outside a reply.
        case denied(String)
        /// The WebSocket upgrade was refused, such as 403 for an `Origin` the server rejects.
        case rejected(status: Int)
        /// The server closed the connection until the user signs in (`CloseAdvice`): it revoked
        /// the credentials, which `signInNeeded` explains, or the connection never signed in.
        case signedOut
    }

    public enum Failure: Error, Hashable, Sendable {
        case notConnected
        case notSignedIn
        case unsupported(capability: String)
        /// The result listed no `write_url` for an attachment (§4.8.3).
        case attachmentNotAccepted
        /// No addition is open on this connection for a code to approve (§4.11.1).
        case noAddition
    }

    /// The seams tests replace: the transport, the clock, and the random parts.
    public struct Environment: Sendable {
        public var makeTransport: @Sendable (ServerRecord) -> any FrameTransport
        public var sleep: @Sendable (Duration) async throws -> Void
        /// A factor in [0.5, 1.5) applied to each backoff delay.
        public var jitter: @Sendable () -> Double
        public var makeRequestID: @Sendable () -> String
        /// An unguessable value: an email proposal's `state` (§4.11.1), and an authorization
        /// request's `state` and PKCE verifier (§4.12.2).
        public var makeState: @Sendable () -> String
        public var agent: String
        /// `limit` of a history page that pages backward.
        public var pageSize: Int
        /// How long a signed-in connection must last before backoff starts over.
        public var stableAfter: Duration
        /// The HTTP `PUT` of an attachment to its `write_url` (§4.8.3).
        public var writeEmbed: EmbedWrite
        /// The fetch of a custom emoji catalog (`ext:emoji`).
        public var fetchEmojiCatalog: @Sendable (URL) async throws -> Data
        /// The GET of `?apron_connection_status=1` after a failed upgrade.
        public var fetchConnectionStatus: ConnectionStatusFetch
        /// A site's API, asked about a link in a draft (`DraftLinkPreviews`).
        public var fetchLinkSite: DraftLinkPreviews.Fetch
        /// The least time between two read cursors sent for one room. Each is a frame, and
        /// Cloudflare's server closes a connection over 60 frames a minute.
        public var readCursorInterval: Duration
        /// How typing goes out and how long others show as typing (§4.6).
        public var typing: TypingTimes
        /// The wall clock, which mutes end by (§4.5).
        public var now: @Sendable () -> Date
        /// How long a room's first page waits for its thread listing, so the thread cards come
        /// with its messages. A slow listing still installs when it comes. Real time, not
        /// `sleep`, which tests release one sleep at a time.
        public var threadsWait: Duration
        /// The domains this build may ask passkeys for (`PasskeyDomains.app`).
        public var passkeyDomains: PasskeyDomains
        /// The streaming `GET` of live text (v10 §4.8.5).
        public var readLiveText: LiveTextRead
        /// The streaming `PUT` of live text the composer types (`/live`, §4.8.5).
        public var writeLiveText: LiveTextWrite
        /// How long a new connection may take to bring its `server` frame. Real time, not `sleep`.
        public var opening: OpeningTimes
        /// What Ladle sends a sign-in page as itself (§4.12.2).
        public var authorizationClient: AuthorizationClient
        /// How long a request waits for its result. Real time, not `sleep`.
        public var requestTimeout: Duration

        public init(
            makeTransport: @escaping @Sendable (ServerRecord) -> any FrameTransport,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.5 ..< 1.5) },
            makeRequestID: @escaping @Sendable () -> String = { UUID().uuidString },
            makeState: @escaping @Sendable () -> String = { Base64URL.encode(Data((0 ..< 32).map { _ in UInt8.random(in: .min ... .max) })) },
            agent: String = "ladle-ios/0.1",
            pageSize: Int = 50,
            stableAfter: Duration = .seconds(30),
            writeEmbed: @escaping EmbedWrite = EmbedWriter.live,
            fetchEmojiCatalog: @escaping @Sendable (URL) async throws -> Data = EmojiCatalogFetch.live,
            fetchConnectionStatus: @escaping ConnectionStatusFetch = ConnectionStatusProbe.live,
            fetchLinkSite: @escaping DraftLinkPreviews.Fetch = LinkSiteFetch.live,
            readCursorInterval: Duration = .seconds(5),
            typing: TypingTimes = TypingTimes(),
            now: @escaping @Sendable () -> Date = { Date() },
            threadsWait: Duration = .seconds(3),
            passkeyDomains: PasskeyDomains = .app,
            readLiveText: @escaping LiveTextRead = LiveTextFetch.live,
            writeLiveText: @escaping LiveTextWrite = LiveTextWriter.live,
            opening: OpeningTimes = OpeningTimes(),
            authorizationClient: AuthorizationClient = .ladle,
            requestTimeout: Duration = Connection.defaultRequestTimeout
        ) {
            self.opening = opening
            self.authorizationClient = authorizationClient
            self.requestTimeout = requestTimeout
            self.readLiveText = readLiveText
            self.writeLiveText = writeLiveText
            self.passkeyDomains = passkeyDomains
            self.makeTransport = makeTransport
            self.sleep = sleep
            self.jitter = jitter
            self.makeRequestID = makeRequestID
            self.makeState = makeState
            self.agent = agent
            self.pageSize = pageSize
            self.stableAfter = stableAfter
            self.writeEmbed = writeEmbed
            self.fetchEmojiCatalog = fetchEmojiCatalog
            self.fetchConnectionStatus = fetchConnectionStatus
            self.fetchLinkSite = fetchLinkSite
            self.readCursorInterval = readCursorInterval
            self.typing = typing
            self.now = now
            self.threadsWait = threadsWait
        }

        public static let live = Environment(makeTransport: { record in
            WebSocketTransport(url: record.url, origin: record.origin)
        })
    }

    public private(set) var record: ServerRecord
    /// When the wait before the next reconnect ends, while `status` is `reconnecting`.
    public private(set) var reconnectAt: Date?
    public private(set) var status: Status = .offline {
        didSet {
            if status == .signedIn { problemDismissed = false }
            if oldValue == .signedIn, status != .signedIn {
                let newest = store.roomIDs.flatMap { [store.latestLogID(of: $0), store.messages(in: $0).last?.messageID] }
                wentAway = (newest.compactMap(\.self).max(), queueSent)
            }
        }
    }
    /// Where the log was, and how many queued actions had gone, when the session last left
    /// signed in: what Back online counts from.
    @ObservationIgnored var wentAway: (after: LogID?, sentBefore: Int)?
    /// Queued actions sent this launch.
    public internal(set) var queueSent = 0
    /// The connection problem's banner was closed with its ×: it stays away until the connection
    /// is back, and shows again if the problem comes back after (apron-web's corner error).
    public var problemDismissed = false
    /// The latest `server` frame (§3.1).
    public private(set) var server: ServerInfo?
    public private(set) var you: UserObject?
    /// Your chosen status (§4.5.1), taken only from `you` (§4.5.2): others' objects about you
    /// carry the shown one. `""` is no status; nil, none known (the default, `online`).
    public private(set) var chosenStatus: String?
    /// Optional statuses this server answered something else for, which the picker stops offering.
    public internal(set) var unsupportedStatuses: Set<String> = []
    /// The address a code was mailed to, while the proposing connection lasts (§4.11.2).
    public private(set) var pendingEmail: String?
    /// What the server said when it would not take a connection, such as "Demo temporarily
    /// unavailable", until the next connection. Fetched once per failed upgrade (`Connection.probe`).
    public private(set) var unavailableMessage: String?
    /// Why the saved token stopped working, until the user signs in again.
    public private(set) var signInNeeded: String?
    /// Whether this account has a token to sign back in with: false for a guest the server gave
    /// none, whose `user_id` ends with its connection (apron-web's `registeredSession`).
    public private(set) var resumable = false
    public private(set) var store = ReplayStore()
    public private(set) var users = UserDirectory()
    public private(set) var joinedRoomIDs: Set<String> = []
    /// Transient notices (§3.5.3), newest last. Never installed as snapshots.
    public internal(set) var notices: [Notice] = []
    /// The message the composer is typing live (`/live`), until it is finished.
    public internal(set) var liveMessage: LiveMessage?
    public private(set) var histories: [String: RoomHistory] = [:]
    /// Each room's first page while it loads, so a second `open` waits for it.
    @ObservationIgnored private var openings: [String: Task<Void, Error>] = [:]
    /// Rooms a `room_update` just joined that were read before, to page on from where they were read.
    @ObservationIgnored private var joinedAfterReading: Set<String> = []
    /// Each room's latest listing of its threads, by `room_id` (`threadListing`).
    @ObservationIgnored private var threadListings: [String: ThreadListing] = [:]
    /// The rooms whose first page and thread listing are loading, which the timeline holds back.
    public private(set) var held: Set<String> = []
    /// Threads this device started, by the message each was started from (`startThread`).
    @ObservationIgnored var startedThreads: [LogID: String] = [:]
    /// The rooms on screen, which a catch-up pages before the others.
    @ObservationIgnored private var onScreen: Set<String> = []
    /// This user's read cursor per room (§4.6): the server's, or the one this device sent.
    public private(set) var readCursors: [String: LogID] = [:]
    /// The other members' read cursors in each room, by `user_id` (§4.6), for read receipts; before
    /// `you` is known, the account's own too, until the sign-in takes them (`takeReadCursors`).
    public private(set) var readers: [String: [String: LogID]] = [:]
    /// Read Receipts on this device, shared with every other server's session.
    public let receiptSettings: ReceiptSettings
    /// The cursor last sent for each room, so turning Read Receipts back on sends only what moved.
    @ObservationIgnored var readSent: [String: LogID] = [:]
    /// Live texts read or being read, by `url` (`ServerSession+LiveText`), the most recently
    /// asked for last.
    @ObservationIgnored var liveTexts: [URL: LiveText] = [:]
    @ObservationIgnored var liveTextOrder: [URL] = []
    /// How far this user has read each room on this device.
    public private(set) var readPositions: [String: LogID] = [:]
    /// Everyone else typing, by `room_id` (§4.6), in the order they last started or refreshed.
    public internal(set) var typing: [String: [Typist]] = [:]
    /// When this user was last said to be typing in each room, and the timers that end it.
    @ObservationIgnored var typingSentAt: [String: ContinuousClock.Instant] = [:]
    /// Your pause (§4.5 `mute` without `room_id`) as the server last said; `pause` is it while it lasts.
    public internal(set) var pausedUntil: MuteEnd?
    /// Each room's mute (§4.5 `mute` with its `room_id`) as the server last said; `mute(of:)` reads it.
    public internal(set) var roomMutes: [String: MuteEnd] = [:]
    @ObservationIgnored var muteExpiry: Task<Void, Never>?
    /// Whether the app is idle (§4.5 `idle`), since when, and what this connection's server was told.
    @ObservationIgnored var wantsIdle = false
    @ObservationIgnored var idleInputAt: Date?
    @ObservationIgnored var idleReport: IdleReport?
    @ObservationIgnored var idleSending: Task<Void, Never>?
    /// Waits the server asked for, by what they hold back (`ServerSession+Limits`), and whose.
    public internal(set) var limits: [LimitScope: LimitWait] = [:]
    @ObservationIgnored var limitsUserID: String?
    private var formerUserIDs: Set<String> = []
    /// The fraction written of each of this user's uploads in flight, by `embed_id` (§4.8.3).
    public internal(set) var uploadProgress: [String: Double] = [:]
    /// Custom emoji catalogs fetched, by `catalog_url` (`ext:emoji`).
    public internal(set) var emojiCatalogs: [URL: EmojiCatalog] = [:]
    /// The server's commands for this user (`loadCommands(in:)`), kept across reconnects until a
    /// fresh list replaces it and dropped when another account signs in.
    public internal(set) var commands: ServerCommands?
    /// The last `ext:command_list` ask failed, so the reference says its list may be missing or out of date.
    public private(set) var commandListFailed = false
    /// Who `/help` was last asked as: on which connection, by which user, with which roles.
    @ObservationIgnored private var commandsAskedAs: CommandsAsker?
    /// The room whose next `/help` list is the answer to `loadCommands(in:)`, which the timeline never shows.
    @ObservationIgnored private var commandsNoticeAwaited: String?
    /// Counts connections, so a list asked for on one is not taken as asked on the next.
    @ObservationIgnored private(set) var connectionNumber = 0
    /// The catalog URLs asked for, fetched or failed: none is fetched twice.
    @ObservationIgnored var emojiCatalogsAsked: Set<URL> = []
    /// The current catalog as the gate last let it show, which `emojiCatalog` reuses while
    /// neither changes.
    @ObservationIgnored var gatedEmojiCatalog: (url: URL, gate: MediaGate, shown: EmojiCatalog)?
    /// The viewer's media choices, shared with every other server's session.
    public let mediaSettings: MediaSettings
    /// The private rooms whose "You were added" banner shows, shared with every other server's session.
    public let addedRooms: AddedRooms
    /// The rooms list's order and folded threads, shared with every other server's session.
    public let roomArrangement: RoomArrangement
    /// How far each account has seen the reactions to its messages, shared by every session.
    public let seenReactions: SeenReactions
    /// Rooms that arrive joined without this device asking (`noteArrivals`).
    @ObservationIgnored var arrivals = ArrivalWatch()
    /// Rooms someone else added you to while this session watched (`ArrivalWatch`), as apron-web's
    /// `UnreadTracker.addedTo`: each counts unread from your join (`joinFloor`).
    public internal(set) var addedTo: Set<String> = []
    /// The server answered a `room_join` or `room_leave` with another's `user_id` as `unsupported`
    /// (§4.2.2): adding and removing others is no longer offered.
    public internal(set) var memberChangesUnsupported = false
    /// Where this server's history is kept on the device, and for how long; nil keeps nothing.
    public let keeping: HistoryKeeping?
    /// Everything this session holds or has kept of the server's history: `store` and what the
    /// device holds below what `store` shows. What a kept log and an export are written from.
    public internal(set) var kept = ReplayStore()
    /// Each restored room's kept sync: the spans the device holds beyond what `store` shows, which
    /// a page starting inside one reads from the device (`page`); what this session loads is in
    /// `histories`, and a kept write takes both (`keptSpans`).
    @ObservationIgnored var keptCoverage: [String: KeptSync] = [:]
    /// When each room was last caught up, as kept.
    @ObservationIgnored var caughtUp: [String: Date] = [:]
    @ObservationIgnored var restoring: Task<Void, Never>?
    @ObservationIgnored var keptSave: Task<Void, Never>?
    /// Moves on each delete of kept history, so a write that was under way goes with it.
    @ObservationIgnored var keptGeneration = 0

    /// What to call this server: the name the user gave it, else the server's `title` (§3.1),
    /// else its host. Shown with the host where the user picks a server, so a server can't pass
    /// as another by copying its title.
    public var serverName: String {
        guard record.label == ServerRecord.defaultLabel(for: record.url),
              let title = server?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
        else { return record.label }
        return TextDirection.withoutOverrides(title)
    }

    /// The server's `avatar` (§3.1), where avatars may load from.
    public var serverAvatarURL: URL? {
        server?.avatar.flatMap { URL(string: $0) }.flatMap { mediaGate.decide($0, for: .avatar).url }
    }

    /// Who this session is on its server, for telling its record from another account's there:
    /// `you` as shown, else the saved account (`ServerRecord.accountLabel`), nil with neither.
    public var accountName: String? {
        if let you { return displayName(for: you) }
        return record.account == nil ? nil : record.accountLabel
    }

    /// Your own avatar (§4.8.6), where it may load.
    public var accountAvatarURL: URL? { you.flatMap { avatarURL(of: $0.userID) } }

    /// Whether a token is saved for this server, which the next connection resumes with.
    var hasSavedToken: Bool { record.credential == .fromURL && ((try? tokens.token(for: record.id)) ?? nil) != nil }

    /// Whether this account signed in with scheme `guest`.
    public var isGuest: Bool { record.account?.scheme == "guest" }

    /// Whether this user may write: post, react, reply, edit, move, delete, join, leave and start
    /// threads (the `write` row of `ext:limits`), as `permissions.write` says.
    public var mayWrite: Bool { permissions.write }

    /// Called when the user types in a composer, which is input to `Attention`.
    public var onInput: (@MainActor () -> Void)?

    /// Called when the account on `record` changes, so the owner can persist it.
    public var onRecordChange: (@MainActor (ServerRecord) -> Void)?

    /// The previews of a draft's links that go out with it (`DraftLinkPreviews`), shared by
    /// every server's composer.
    public let linkPreviews: DraftLinkPreviews
    private let tokens: any TokenStore
    private let positions: any ReadPositionStore
    let environment: Environment
    private(set) var connection: Connection?
    private var runTask: Task<Void, Never>?
    /// Counts `start` and `suspend` calls, so a suspend that a start overtook keeps the connection.
    @ObservationIgnored var suspensions = 0
    /// The email proposals this device made, by `state`, shared by every session.
    public let proposals: Proposals
    /// The account whose saved token the server refused, until the next sign-in: a passkey
    /// account then signs back in with a tap (`passkeyHold`), as apron-web holds the session.
    public internal(set) var heldAccount: ServerRecord.Account?
    /// An addition proposed on this connection (§4.11.1), which only it can approve with a code.
    public internal(set) var pendingAddition: PendingAddition?
    @ObservationIgnored var pendingProposalState: String?

    public init(record: ServerRecord, tokens: any TokenStore, positions: any ReadPositionStore = InMemoryReadPositionStore(),
                mediaSettings: MediaSettings = MediaSettings(), addedRooms: AddedRooms = AddedRooms(),
                roomArrangement: RoomArrangement = RoomArrangement(), seenReactions: SeenReactions = SeenReactions(), keeping: HistoryKeeping? = nil,
                proposals: Proposals = Proposals(), linkPreviews: DraftLinkPreviews? = nil, receiptSettings: ReceiptSettings = ReceiptSettings(),
                outboxFile: OutboxFile? = nil, environment: Environment = .live) {
        self.record = record
        self.outboxFile = outboxFile
        switch record.credential {
        case .signInAgain:
            signInNeeded = Self.signedOutByUpdate
            heldAccount = record.account
        case .unproven:
            signInNeeded = Self.updateUnfinished
            heldAccount = record.account
        case .fromURL:
            break
        }
        do {
            outbox = try outboxFile?.read() ?? []
        } catch {
            outboxFile?.moveAside()
            outboxUnreadable = true
        }
        self.receiptSettings = receiptSettings
        self.linkPreviews = linkPreviews ?? DraftLinkPreviews(fetch: environment.fetchLinkSite, now: environment.now)
        self.mediaSettings = mediaSettings
        self.addedRooms = addedRooms
        self.proposals = proposals
        self.roomArrangement = roomArrangement
        self.seenReactions = seenReactions
        self.keeping = keeping
        self.tokens = tokens
        self.positions = positions
        self.environment = environment
    }

    // MARK: Lifecycle

    /// Connects, and keeps reconnecting until `stop()`. A no-op while running. Connecting on
    /// purpose ends a `disconnect`.
    public func start() {
        isDisconnected = false
        suspensions += 1
        guard runTask == nil else { return }
        status = .connecting
        restoreKept()
        runTask = Task { await run() }
    }

    /// The server pane's Disconnect was used (apron-web #177): the app coming back or the network
    /// returning leaves this session offline until connecting again on purpose (`start`).
    public private(set) var isDisconnected = false

    /// Closes the connection and keeps it closed, as apron-web's Disconnect: what is being typed
    /// live is finished, read positions and the kept history are written, and the saved session
    /// stays, so connecting again (`start`, or the next launch) signs back in without asking.
    public func disconnect() async {
        await suspend()
        isDisconnected = true
        status = .offline
    }

    public func stop() async {
        closeLiveTyping()
        runTask?.cancel()
        runTask = nil
        let opening = openingConnection
        openingConnection = nil
        await opening?.close()
        await connection?.close()
        connection = nil
        unavailableMessage = nil
        status = .offline
        if outboxNotKept { saveOutbox() }
    }

    /// Replaces the record; a changed origin reconnects, also after a refused upgrade. The
    /// address never changes: a new one is a new record (`SessionStore.save`).
    public func update(_ newRecord: ServerRecord) async {
        precondition(newRecord.id == record.id && newRecord.url == record.url, "a new address is a new record")
        let reconnect = newRecord.origin != record.origin
        record = newRecord
        guard reconnect else { return }
        await stop()
        start()
    }

    /// Forgets the token and the account, and reconnects without an identity. The history kept
    /// here stays for when the account signs back in, unless `keepingHistory` is false (#199):
    /// then it goes once signing out is done, only this account's.
    public func signOut(keepingHistory: Bool = true) async {
        let forget = keepingHistory ? nil : you?.userID
        if forget == nil { await flushKept() }
        try? tokens.setToken(nil, for: record.id)
        resumable = false
        heldAccount = nil
        setAccount(nil)
        await stop()
        outbox = []
        outboxFile?.remove()
        outboxUnreadable = false
        resetChatState()
        if let forget { forgetKept(of: forget) }
        you = nil
        chosenStatus = nil
        start()
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            status = .connecting
            let connection = Connection(transport: environment.makeTransport(record), makeRequestID: environment.makeRequestID,
                                        requestTimeout: environment.requestTimeout)
            var minimumDelay = Duration.zero
            var stayedUp = false
            var upgradeFailure: UpgradeFailure?
            let limit = environment.opening.wait(sinceQuietDrop: lastQuietDrop.map { ContinuousClock.now - $0 })
            let opening = Task {
                try await Task.sleep(for: limit)
                await connection.dropQuiet()
            }
            defer { opening.cancel() }
            openingConnection = connection
            var greeted = false
            do {
                let greeting = try await connection.connect()
                opening.cancel()
                if openingConnection === connection { openingConnection = nil }
                // Replaced while it opened (`networkReturned`, `stop`): another run owns the session now.
                try Task.checkCancellation()
                greeted = true
                server = greeting
                unavailableMessage = nil
                self.connection = connection
                connectionNumber += 1
                commandsNoticeAwaited = nil
                let reader = Task { for await notification in connection.notifications { handle(notification) } }
                let resumes = resumesSavedToken
                resumesSavedToken = true
                await restoring?.value
                if resumes, record.credential == .fromURL, let token = try? tokens.token(for: record.id) {
                    minimumDelay = await resume(with: token, on: connection) ?? .zero
                } else {
                    status = .signedOut
                }
                let opened = ContinuousClock.now
                await reader.value
                stayedUp = status == .signedIn && ContinuousClock.now - opened >= environment.stableAfter
            } catch Connection.Failure.rejected(let code) {
                upgradeFailure = .rejected(code)
            } catch is RPCError {
            } catch Connection.Failure.invalidServerFrame {
            } catch {
                upgradeFailure = .unreachable
            }

            if openingConnection === connection { openingConnection = nil }
            if !greeted, Task.isCancelled {
                await connection.close()
                return
            }
            if await connection.wentQuiet { lastQuietDrop = .now }
            await connection.close()
            if self.connection === connection { self.connection = nil }
            pendingEmail = nil
            pendingAddition = nil
            clearTyping()
            for roomID in histories.keys {
                histories[roomID]?.isLive = false
                histories[roomID]?.catchUpFailed = false
            }
            if Task.isCancelled { return }
            if let upgradeFailure {
                let report = await Connection.probe(url: record.url, origin: record.origin, fetch: environment.fetchConnectionStatus)
                if Task.isCancelled { return }
                unavailableMessage = report?.message
                minimumDelay = report?.retryAfter ?? .zero
                if case .rejected(let code) = upgradeFailure, !(code == 429 || code >= 500) {
                    status = .stopped(.rejected(status: code))
                    break
                }
            }
            if let error = await connection.connectionError {
                if error.code == RPCError.Code.denied {
                    status = .stopped(.denied(error.message))
                    break
                }
                minimumDelay = max(minimumDelay, error.retryAfter ?? .zero)
            }
            if let frame = await connection.closeFrame {
                switch CloseAdvice(frame) {
                case .reconnect:
                    break
                case .backOff:
                    minimumDelay = max(minimumDelay, CloseAdvice.backOffDelay)
                case .awaitSignIn:
                    status = .stopped(.signedOut)
                case .credentialsRevoked(let reason):
                    try? tokens.setToken(nil, for: record.id)
                    resumable = false
                    if record.account != nil { heldAccount = record.account }
                    setAccount(nil)
                    resetKept()
                    signInNeeded = reason
                    status = .stopped(.signedOut)
                }
                if status == .stopped(.signedOut) { break }
            }

            attempt = stayedUp ? 1 : attempt + 1
            let delay = max(Self.backoff(attempt: attempt, jitter: environment.jitter()), minimumDelay)
            reconnectAt = environment.now().addingTimeInterval(Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            status = .reconnecting(attempt: attempt, delay: delay)
            do { try await environment.sleep(delay) } catch { return }
        }
        runTask = nil
    }

    /// The connection `run` is opening, before its greeting: a run cancelled meanwhile is parked
    /// in `connect()` until that socket ends, so whoever cancels it closes this too.
    @ObservationIgnored private var openingConnection: Connection?

    /// When a connection was last dropped for staying quiet, for `OpeningTimes.patient`.
    @ObservationIgnored private var lastQuietDrop: ContinuousClock.Instant?

    /// Whether the device has a network, as the app's path monitor last said (`networkChanged`).
    public private(set) var networkAvailable = true

    /// The device's network went or came back. Its return reconnects at once (`networkReturned`).
    public func networkChanged(available: Bool) {
        guard available != networkAvailable else { return }
        networkAvailable = available
        if available { networkReturned() }
    }

    /// The network came back (apron-web #216): a connection still opening, or a wait between
    /// attempts, gives way to a new connection at once, its backoff starting over. A session
    /// signed in or signed out keeps its connection; a stopped one starts again.
    public func networkReturned() {
        guard !isDisconnected else { return }
        let opening = status == .connecting && connection == nil
        let waiting = if case .reconnecting = status { true } else { false }
        guard runTask != nil, opening || waiting else { return start() }
        runTask?.cancel()
        runTask = nil
        let replaced = openingConnection
        openingConnection = nil
        Task { await replaced?.close() }
        start()
    }

    /// A connection that never reached the server's greeting, the only time the probe runs.
    private enum UpgradeFailure {
        case rejected(Int)
        case unreachable
    }

    /// `min(60 s, 1 s × 2^min(6, attempt − 1))`, scaled by `jitter`: Cloudflare's client guide
    /// asks for 1 s doubling to 60 s, ±50%.
    public static func backoff(attempt: Int, jitter: Double) -> Duration {
        let exponent = min(6, max(0, attempt - 1))
        let base = min(Duration.seconds(60), .seconds(1) * (1 << exponent))
        return base * jitter
    }

    // MARK: Sign-in

    /// Sends one `auth`. A sign-in pipelines `room_list` right behind it (§3.2.2). It goes on a
    /// connection with no identity yet: a signed-in one is replaced first, since servers refuse a
    /// second `auth` ("Identity switching requires reconnect"), and a stopped session connects
    /// again. Neither presents the saved token, which stays saved until this sign-in succeeds.
    @discardableResult
    public func signIn(_ method: SignIn) async throws -> SignInOutcome {
        let stopped = if case .stopped = status { true } else { false }
        if status == .signedIn || stopped || connection == nil { try await connectAfresh() }
        guard let connection else { throw Failure.notConnected }
        return try await authenticate(method, on: connection)
    }

    /// A new connection that presents no saved token, once its server frame is in.
    func connectAfresh() async throws {
        await stop()
        resumesSavedToken = false
        start()
        let deadline = ContinuousClock.now + .seconds(20)
        while status != .signedOut {
            switch status {
            case .stopped, .reconnecting: throw Failure.notConnected
            default: break
            }
            guard ContinuousClock.now < deadline else { throw Failure.notConnected }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// False for the one connection a `signIn` opens, which must not resume the saved token.
    @ObservationIgnored private var resumesSavedToken = true

    /// Resumes the saved token; a refusal with `retry_after` (an account's connection limit, or
    /// too many attempts) closes the connection and returns the wait before the next one.
    private func resume(with token: String, on connection: Connection) async -> Duration? {
        do {
            try await authenticate(.token(token), on: connection, resuming: true)
        } catch let error as RPCError where error.code == RPCError.Code.denied || error.code == RPCError.Code.invalidParams {
            try? tokens.setToken(nil, for: record.id)
            resumable = false
            if record.account != nil { heldAccount = record.account }
            setAccount(nil)
            resetKept()
            signInNeeded = error.message
            status = .signedOut
        } catch {
            await connection.close()
            return (error as? RPCError)?.retryAfter
        }
        return nil
    }

    @discardableResult
    func authenticate(_ method: SignIn, on connection: Connection, resuming: Bool = false) async throws -> SignInOutcome {
        guard record.credential != .unproven else { throw UpdateUnfinished() }
        // A sign-in starts without mutes: the server sends those in effect after its result
        // (§4.5), which may be applied before this function sees the result.
        if method.authenticates { resetMutes() }
        let state = environment.makeState()
        if method.proposes {
            // Remembered before it goes out: its link may come back before its result does.
            proposals.remember(Proposal(kind: .signIn, server: record.id, state: state,
                                        email: { if case .emailProposal(let address) = method { address } else { nil } }(),
                                        expires: environment.now().addingTimeInterval(Proposals.lifetime)), now: environment.now())
        }
        let auth = try await connection.send("auth", params: method.params(agent: environment.agent, state: state))
        let rooms = method.authenticates ? try await connection.send("room_list", params: Self.roomListParams) : nil
        let before = status
        if method.authenticates { status = .signingIn }
        let result: JSONValue
        do {
            result = try await auth.value
        } catch {
            status = before
            if method.proposes { proposals.forget(state) }
            // A guest sign-in unanswered, or failing on the server's side, may still take hold on
            // that connection later: it is given up, and the next sign-in has its own (apron-web #223).
            if case .guest = method, error as? Connection.Failure == .timedOut || (error as? RPCError)?.code == RPCError.Code.internalError {
                await connection.close()
            }
            throw error
        }
        guard let identity = UserObject(result["you"]) else {
            status = before
            switch method {
            case .emailProposal(let address):
                pendingEmail = address
                pendingProposalState = state
                return .codeSent(to: address)
            case .externalBegin:
                return .authorize(try authorization(result, for: .signIn))
            default:
                throw Failure.notSignedIn
            }
        }
        if let used = usedProposalState(method, state: state) { proposals.forget(used) }
        // Resuming the saved token keeps how the account signed in and what was added since,
        // as apron-web keeps `signedInWith` beside its token.
        let kept = resuming ? record.account.flatMap { $0.userID == identity.userID ? $0 : nil } : nil
        try await adoptSignIn(identity, result: result, method: kept?.scheme ?? method.method, presented: method.presentedToken,
                          registered: method.registers, rooms: rooms, on: connection, added: kept?.added ?? [])
        return .signedIn(identity)
    }

    /// The `state` of the proposal a code or link approved (§4.11.1: approval uses it up).
    private func usedProposalState(_ method: SignIn, state: String) -> String? {
        switch method {
        case .emailCode: pendingProposalState
        default: nil
        }
    }

    /// Makes `identity` this connection's account after a sign-in: the token in `result` (else
    /// the one presented) is saved, the account is recorded as signed in by `method`, and the
    /// rooms listed behind the `auth` are applied. `keepsState` follows a guest becoming an
    /// account under a new `user_id` as a rename, keeping its rooms.
    func adoptSignIn(_ identity: UserObject, result: JSONValue, method: String, presented: String?, registered: Bool,
                     rooms: Connection.Reply?, on connection: Connection, keepsState: Bool = false, added: [String] = []) async throws {
        guard record.credential != .unproven else { throw UpdateUnfinished() }
        // The account's cursors applied before it was `you`: taken before a reset here, and again
        // after the last point `you` could still be someone else or nil.
        var earlyCursors = takeReadCursors(of: identity.userID)
        if let previous = you, previous.userID != identity.userID {
            if keepsState { followRename(from: previous.userID, to: identity.userID) } else { resetChatState() }
        }
        // The listing behind this sign-in is the new baseline; a passkey added to the account
        // sends none, and keeps the one it has.
        if rooms != nil { arrivals.listed = false }
        readPositions = positions.positions(server: record.id, user: identity.userID)
        let bearer = result["token"]?.stringValue ?? presented
        // Whatever this device kept of the account shows once it is `you`, so its own activity
        // arriving meanwhile still counts as its own.
        let restoresKept = bearer != nil && you == nil && store == ReplayStore()
        try tokens.setToken(bearer, for: record.id)
        resumable = bearer != nil
        you = identity
        chosenStatus = identity.json["status"]?.stringValue
        users.replace(with: identity)
        if restoresKept, await restoreKeptOnSignIn(identity) {
            you = identity
            users.replace(with: identity)
        }
        earlyCursors.merge(takeReadCursors(of: identity.userID)) { max($0, $1) }
        for (roomID, read) in earlyCursors.sorted(by: { codePointLess($0.key, $1.key) }) { advanceCursor(roomID, to: read) }
        pendingEmail = nil
        pendingProposalState = nil
        signInNeeded = nil
        heldAccount = nil
        setAccount(ServerRecord.Account(userID: identity.userID, name: identity.json["name"]?.stringValue, scheme: method, added: added), signedIn: true)
        status = .signedIn
        // A welcome speaks to whoever connected; an account signed in by a code, or given a token
        // of its own, is past it (apron-web's `dropWelcomes`).
        if registered || result["token"]?.stringValue != nil { notices.removeAll(where: \.welcome) }
        // A connection starts attended (§4.5): an idle app says so at once.
        syncIdle()
        var listed = rooms == nil
        if let rooms {
            do {
                applyRoomList(try await rooms.value)
                listed = true
            } catch {
                relistJoined(after: Self.relistWait(error, after: nil), on: connection)
            }
        }
        roomsListed = true
        await catchUp(on: connection, listed: listed)
        sendCursorsReadAway()
        Task { await drainOutbox() }
    }

    /// After an addition, which changes no one (§4.10, §4.11.3, §4.12.4): a `token` in its
    /// result replaces the saved one (§3.2.1), and without one the saved token stays.
    func saveRotatedToken(from result: JSONValue) throws {
        guard let token = result["token"]?.stringValue else { return }
        try tokens.setToken(token, for: record.id)
        resumable = true
    }

    private static let roomListParams: JSONValue = ["filter": "joined", "members": true]

    /// A joined listing that failed for the moment is asked again on its connection, 5 s later,
    /// then twice as long each time, at most a minute, never under a refusal's `retry_after`, as
    /// apron-web's (#223). A definitive refusal is not asked again.
    private func relistJoined(after wait: Duration?, on connection: Connection) {
        guard let wait else { return }
        let sleep = environment.sleep
        Task { [weak self] in
            guard (try? await sleep(wait)) != nil, let self, self.connection === connection, self.status == .signedIn else { return }
            do {
                self.applyRoomList(try await self.ask("room_list", Self.roomListParams, on: connection))
            } catch {
                self.relistJoined(after: Self.relistWait(error, after: wait), on: connection)
            }
        }
    }

    /// How long until a failed joined listing is asked again, or nil when it is not.
    private static func relistWait(_ error: Error, after last: Duration?) -> Duration? {
        let rpc = error as? RPCError
        if let code = rpc?.code, [RPCError.Code.denied, RPCError.Code.invalidParams, RPCError.Code.unsupported].contains(code) { return nil }
        if let failure = error as? Connection.Failure, failure != .timedOut { return nil }
        let next = last.map { min($0 * 2, .seconds(60)) } ?? .seconds(5)
        return max(next, rpc?.retryAfter ?? .zero)
    }

    /// The signed-in account changed its `user_id` (§3.3.3: `you` replaces the connection's
    /// identity; logged records keep the old one, which clients may treat as the new). The saved
    /// account, the read positions and the queued messages follow it, and the old id stays ours.
    private func followRename(from old: String, to new: String) {
        users.rename(from: old, to: new)
        formerUserIDs.insert(old)
        positions.rename(server: record.id, from: old, to: new)
        roomArrangement.rename(server: record.id, from: old, to: new)
        seenReactions.rename(server: record.id, from: old, to: new)
        for index in outbox.indices where outbox[index].userID == old { outbox[index].userID = new }
        if let kept = users.user(new).flatMap(UserObject.init) { you = kept }
        if let account = record.account {
            setAccount(ServerRecord.Account(userID: new, name: account.name, scheme: account.scheme, added: account.added))
        }
    }

    /// A complete `you` from a `me` result (§3.3.1): it replaces what is kept, a changed `user_id`
    /// is followed as a rename, and the saved account takes its name.
    func adopt(_ identity: UserObject) {
        if let you, you.userID != identity.userID { followRename(from: you.userID, to: identity.userID) }
        users.replace(with: identity)
        you = identity
        chosenStatus = identity.json["status"]?.stringValue
        if let account = record.account {
            setAccount(ServerRecord.Account(userID: identity.userID, name: identity.json["name"]?.stringValue, scheme: account.scheme,
                                            added: account.added))
        }
    }

    /// Whether `userID` is this account's, now or before it changed its `user_id`.
    public func isYou(_ userID: String) -> Bool {
        userID == you?.userID || formerUserIDs.contains(userID)
    }

    /// A way back in was added to the signed-in account (§4.10, §4.11.3).
    func noteAdded(_ scheme: String) {
        guard var account = record.account, !account.methods.contains(scheme) else { return }
        account.added.append(scheme)
        setAccount(account)
    }

    /// Records who is signed in; `signedIn` with a sign-in here, whose token came from `url`.
    private func setAccount(_ account: ServerRecord.Account?, signedIn: Bool = false) {
        let credential = signedIn ? .fromURL : record.credential
        guard record.account != account || record.credential != credential || (signedIn && !record.hasSignedIn) else { return }
        record.account = account
        record.credential = credential
        if signedIn { record.hasSignedIn = true }
        onRecordChange?(record)
    }

    /// Why a record build 278 saved is signed out (`SessionStore.load`).
    static let signedOutByUpdate = "The update signed you out of this account."
    nonisolated static let updateUnfinished = "This device couldn’t finish updating this server. Free up some space, then open Ladle again."

    /// A sign-in on a record the update hasn't settled (`ServerRecord.Credential.unproven`): what
    /// another address left may still be on the device, and signing in would send it.
    nonisolated struct UpdateUnfinished: Error {}

    /// Keeps since when a passkey sign-in has worked on the server's page here, or forgets it.
    func rememberPasskeyPage(since: Date?) {
        guard record.passkeyPageSince != since else { return }
        record.passkeyPageSince = since
        onRecordChange?(record)
    }

    private func resetChatState() {
        roomsListed = false
        store = ReplayStore()
        users = UserDirectory()
        joinedRoomIDs = []
        notices = []
        commands = nil
        commandListFailed = false
        commandsAskedAs = nil
        commandsNoticeAwaited = nil
        histories = [:]
        threadListings = [:]
        readCursors = [:]
        readers = [:]
        readSent = [:]
        addedTo = []
        readPositions = [:]
        formerUserIDs = []
        clearTyping()
        resetMutes()
        limits = [:]
        memberChangesUnsupported = false
        pendingEdits = [:]
        dropHandoffs()
        resetKept()
    }

    // MARK: Frames

    func handle(_ notification: WireNotification) {
        let params = notification.params
        switch notification.method {
        case "server":
            guard let info = ServerInfo(params: params) else { break }
            // A replacing frame that adds `history` loads the rooms on screen, as if it had been
            // there at sign-in (apron-web #223).
            let gainsHistory = server?.has("history") == false && info.has("history")
            server = info
            if gainsHistory, status == .signedIn {
                for roomID in onScreen.sorted(by: codePointLess) { Task { try? await open(roomID) } }
            }
        case "message":
            guard case .notice(var notice) = MessageFrame(params: params) else { break }
            if let help = CommandHelp(notice: notice) {
                // A list the server gave as data (`ext:command_list`) is the better one.
                if commands?.listed != true { commands = ServerCommands(commands: help.commands, listed: false) }
                if !listsCommands { commandsAskedAs = commandsAsker }
                if commandsNoticeAwaited != nil, commandsNoticeAwaited == notice.roomID {
                    commandsNoticeAwaited = nil
                    break
                }
            }
            if status != .signedIn {
                notice.welcome = true
                notices.removeAll(where: \.welcome)
            } else if notice.roomID == nil {
                notice.roomID = onScreen.sorted(by: codePointLess).first
            }
            notices.append(notice)
        case "room_update":
            for room in params?["joined"]?.arrayValue ?? [] {
                guard let roomID = room["room_id"]?.stringValue, joinedRoomIDs.insert(roomID).inserted else { continue }
                // Read before joining (apron-web #215): nothing came live meanwhile, so it keeps
                // what was read and pages on from there before live records move its checkpoint.
                if status == .signedIn, histories[roomID]?.checkpoint != nil, histories[roomID]?.isLive == true {
                    histories[roomID]?.isLive = false
                    joinedAfterReading.insert(roomID)
                }
            }
            for room in params?["left"]?.arrayValue ?? [] {
                if let roomID = room["room_id"]?.stringValue { joinedRoomIDs.remove(roomID) }
            }
            mergeUsers(params?["users"])
            placeNewRooms()
        case "user":
            if let current = UserObject(params?["you"]) {
                if let you, current.userID != you.userID { followRename(from: you.userID, to: current.userID) }
                users.merge(current)
                if current.userID == you?.userID, let kept = users.user(current.userID) { you = UserObject(kept) }
                if current.userID == you?.userID, let chosen = current.json["status"]?.stringValue { chosenStatus = chosen }
            }
            if params?["new"]?.objectValue?.isEmpty == true, let removed = UserObject(params?["old"]) {
                users.forget(removed.userID)
                store.forget(user: removed.userID)
            }
            if let current = UserObject(params?["new"]) {
                if let old = UserObject(params?["old"]), old.userID != current.userID {
                    if old.userID == you?.userID { followRename(from: old.userID, to: current.userID) } else { users.rename(from: old.userID, to: current.userID) }
                }
                users.merge(current)
                if current.userID == you?.userID, let kept = users.user(current.userID) { you = UserObject(kept) }
            }
        case "activity":
            if let sender = params?["from"]?["user_id"]?.stringValue,
               let roomID = OpaqueID.validated(params?["room_id"]), let read = LogID(params?["read_message_id"]) {
                if isYou(sender) {
                    advanceCursor(roomID, to: read)
                } else if readers[roomID]?[sender].map({ $0 < read }) ?? true {
                    readers[roomID, default: [:]][sender] = read
                    if let from = UserObject(params?["from"]), from.json["name"]?.stringValue != nil { users.merge(from) }
                }
            }
            applyTyping(params)
        case "status":
            applyStatus(params)
        default:
            break
        }
        guard let records = Records(notification: notification) else { return }
        let live = notification.method == "message" && status == .signedIn
        let removals = notification.method == "reactions" ? seenRemovals(records.reactions) : [:]
        install(records)
        if live { adoptEcho(records.messages) }
        seeRemovals(removals)
        if notification.method == "room_update" { noteArrivals() }
        advanceLiveCheckpoints(records)
        goOnAfterFailedCatchUps(records)
        for message in records.messages where message.logID == message.messageID { endTyping(message.from.userID, in: message.roomID) }
        catchUpJoinedAfterReading()
    }

    /// A room whose catch-up failed pages on from its checkpoint once a room record shows its
    /// head past it (the wire fixtures' "History failure preserves live transitions"): a room
    /// record, not a live message, so a server failing every page is not asked on each one.
    private func goOnAfterFailedCatchUps(_ records: Records) {
        guard let connection else { return }
        for (room, _) in records.rooms {
            let roomID = room.roomID
            guard histories[roomID]?.catchUpFailed == true, let checkpoint = histories[roomID]?.checkpoint,
                  let head = store.latestLogID(of: roomID), head > checkpoint else { continue }
            histories[roomID]?.catchUpFailed = false
            Task {
                if let wait = await pageForward(roomID, on: connection) { goOn(after: wait, on: connection) }
            }
        }
    }

    /// Pages each room joined after reading it forward from where it was read, on this connection.
    private func catchUpJoinedAfterReading() {
        guard !joinedAfterReading.isEmpty, let connection else { return }
        let rooms = joinedAfterReading.sorted(by: codePointLess)
        joinedAfterReading = []
        Task {
            for roomID in rooms where isBehind(roomID) {
                if let wait = await pageForward(roomID, on: connection) { goOn(after: wait, on: connection) }
            }
        }
    }

    /// Installs records, then raises the retention floors their rooms state, which drops the
    /// snapshots the server has expired.
    private func install(_ records: Records) {
        store.apply(records)
        kept.apply(records)
        for (room, delivery) in records.rooms {
            if let floor = delivery.floor { raiseFloor(of: room.roomID, to: floor) }
        }
        if !pendingEdits.isEmpty { settleEdits(records.messages) }
        noteFirstSight(Set(records.rooms.map { $0.0.roomID } + records.messages.map(\.roomID) + records.reactions.compactMap(\.roomID)))
        keptChanged()
    }

    /// The server has expired a room's history below `floor`: what is kept goes too, and a span
    /// loaded down there is no longer held.
    private func raiseFloor(of roomID: String, to floor: LogID) {
        store.raiseFloor(of: roomID, to: floor)
        kept.raiseFloor(of: roomID, to: floor)
        guard var history = histories[roomID] else { return }
        let oldest = history.coverage.oldest
        history.coverage.dropBelow(floor)
        // The oldest span went whole: what it knew of the room's start no longer speaks for the
        // next span's lower edge, below which records above the floor may remain.
        if let oldest, oldest.upper < floor, !history.coverage.isEmpty { history.more = true }
        histories[roomID] = history
    }

    private func applyRoomList(_ result: JSONValue) {
        install(Records(roomListResult: result))
        joinedRoomIDs = Set((result["joined"]?.arrayValue ?? []).compactMap { $0["room_id"]?.stringValue })
        mergeUsers(result["users"])
        arrivals.listed = true
        noteArrivals()
        placeNewRooms()
    }

    private func mergeUsers(_ value: JSONValue?) {
        for element in value?.arrayValue ?? [] {
            if let user = UserObject(element) { users.merge(user) }
        }
    }

    /// A live record in a caught-up room moves its checkpoint, so the next catch-up starts there.
    private func advanceLiveCheckpoints(_ records: Records) {
        var latest: [String: LogID] = [:]
        func note(_ roomID: String?, _ logID: LogID?) {
            guard let roomID, let logID else { return }
            latest[roomID] = max(latest[roomID] ?? logID, logID)
        }
        for (room, _) in records.rooms { note(room.roomID, room.logID) }
        for message in records.messages { note(message.roomID, message.logID) }
        for set in records.reactions { note(set.roomID, set.logID) }
        for membership in records.memberships { note(membership.roomID, membership.logID) }
        for (roomID, logID) in latest where histories[roomID]?.isLive == true {
            histories[roomID]?.coverage.advance(to: logID)
        }
    }

    // MARK: History

    /// Marks a room as on screen or not, so a catch-up after a reconnect pages it first.
    /// Leaving a room finishes the message typed live there, as Send would, and ends your typing there.
    /// Whether a room's timeline is on screen.
    public func isOnScreen(_ roomID: String) -> Bool { onScreen.contains(roomID) }

    public func show(_ roomID: String, _ shown: Bool) {
        if shown { onScreen.insert(roomID) } else { onScreen.remove(roomID) }
        if !shown, liveMessage?.roomID == roomID { finishLiveTyping() }
        // Typing ends where it shows once you go elsewhere (apron-web #209).
        if !shown, typingSentAt[roomID] != nil { Task { await stoppedTyping(in: roomID) } }
        if !shown { dropHandoffs(in: roomID) }
    }

    /// Loads the newest page of a room once (§4.3.5 step 3, without a checkpoint). A call while
    /// that page loads returns once it has.
    public func open(_ roomID: String) async throws {
        if let opening = openings[roomID] { return try await opening.value }
        guard histories[roomID] == nil, server?.has("history") == true else { return }
        histories[roomID] = RoomHistory()
        let opening = Task {
            do {
                let request = PageRequest(limit: environment.pageSize)
                let page = try await history(request.params(room: roomID))
                histories[roomID]?.receive(page, for: request)
                histories[roomID]?.isLive = true
            } catch {
                histories[roomID] = nil
                throw error
            }
            await listThreads(of: roomID, waitingAtMost: environment.threadsWait)
        }
        openings[roomID] = opening
        held.insert(roomID)
        defer {
            openings[roomID] = nil
            held.remove(roomID)
        }
        try await opening.value
    }

    /// Installs the room's threads this user has not joined (§4.2.1). Their records are in their
    /// own logs (§4.3.1), so this listing is how a member of the room learns of threads started
    /// while they were away. A refused listing leaves the threads already known. A thread is not
    /// listed: both reference servers refuse nested threads, and they limit `room_list`.
    /// A catch-up's listing goes on its own connection and is always asked afresh.
    private func listThreads(of roomID: String, on connection: Connection? = nil) async {
        guard server?.has("rooms") == true, store.room(roomID)?.parentRoomID == nil,
              let on = connection ?? self.connection else { return }
        _ = try? await threadListing(of: roomID, on: on, fresh: connection != nil).value
    }

    /// Lists the threads of `roomID` this user has not joined (§4.2.1), installs their records and
    /// returns how many the server listed: search's scoped room (apron-web #224). A listing under
    /// way or answered within `threadListingReuse` answers for it, as apron-web's `cachedListing`;
    /// a failed one is asked again.
    public func listThreads(of roomID: String) async throws -> Int {
        try require("rooms")
        guard let connection else { throw Failure.notConnected }
        guard status == .signedIn else { throw Failure.notSignedIn }
        return try await threadListing(of: roomID, on: connection).value
    }

    /// apron-web's `ROOM_LIST_REUSE_MS`.
    static let threadListingReuse: TimeInterval = 10

    private func threadListing(of roomID: String, on connection: Connection, fresh: Bool = false) -> Task<Int, Error> {
        if !fresh, let recent = threadListings[roomID], environment.now().timeIntervalSince(recent.at) < Self.threadListingReuse {
            return recent.task
        }
        let id = UUID()
        let params: JSONValue = ["parent_room_id": .string(roomID), "filter": "not_joined"]
        let task = Task {
            do {
                let result = try await ask("room_list", params, on: connection)
                install(Records(roomListResult: result))
                return result["not_joined"]?.arrayValue?.count ?? 0
            } catch {
                if threadListings[roomID]?.id == id { threadListings[roomID] = nil }
                throw error
            }
        }
        threadListings[roomID] = ThreadListing(id: id, at: environment.now(), task: task)
        return task
    }

    /// `listThreads`, waited for at most `limit`.
    private func listThreads(of roomID: String, waitingAtMost limit: Duration) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let first = FirstOf(done)
            Task {
                await listThreads(of: roomID, on: nil)
                first.resume()
            }
            Task {
                try? await Task.sleep(for: limit)
                first.resume()
            }
        }
    }

    /// Loads the page below the oldest span, while there is one (§4.3.2).
    public func loadOlder(_ roomID: String) async throws {
        guard canLoadOlder(roomID), let state = histories[roomID], state.loading == nil, let before = state.olderBefore else { return }
        histories[roomID]?.loading = .older
        defer { histories[roomID]?.loading = nil }
        do {
            try await page(roomID, PageRequest(before: before, limit: environment.pageSize))
        } catch let error as RPCError where error.code == RPCError.Code.denied && isGuest {
            // aprond's `--limit.guest-history-depth` (Cloudflare's `guestHistoryDepth`): a
            // guest's page back past it, `before` alone, is `denied`, which no other refusal of
            // `before` alone is. The spans loaded stay, as the end.
            histories[roomID]?.olderNeedsSignIn = true
        } catch Failure.notConnected {
            // Away, past what the device kept: the page loads once signed in again.
        } catch Failure.notSignedIn {
        }
    }

    /// The holes between a room's loaded spans, oldest first: what the timeline shows a gap row
    /// for. Each is filled from either side with `fill`.
    public func holes(in roomID: String) -> [LogSpan] { histories[roomID]?.coverage.holes ?? [] }

    /// Loads one page into a hole from one side, from the device while it holds it, then the
    /// server; the hole shrinks, and goes once the spans meet. Nothing while another page of the
    /// room is under way. A guest's page down from above is `before` alone, which the depth may
    /// refuse; neither server counts a page bounded on both sides, so it goes on from below.
    public func fill(_ hole: LogSpan, in roomID: String, _ side: Fill) async throws {
        guard let state = histories[roomID], state.loading == nil, state.coverage.holes.contains(hole) else { return }
        histories[roomID]?.loading = .hole(hole, side)
        defer { histories[roomID]?.loading = nil }
        let fromBelow = PageRequest(after: hole.lower, before: hole.upper, limit: environment.pageSize)
        switch side {
        case .olderFromAbove:
            do {
                try await page(roomID, PageRequest(before: hole.upper, limit: environment.pageSize))
            } catch let error as RPCError where error.code == RPCError.Code.denied && isGuest {
                try await page(roomID, fromBelow)
            }
        case .newerFromBelow:
            try await page(roomID, fromBelow)
        }
    }

    /// Loads the history from a message on, as a link to it opens (link.apron.chat SPEC §2): one
    /// window `after` it, bounded `before` the span above, so the page either meets that span or
    /// leaves a hole between them for the timeline's gap row. True when the room shows the
    /// message; false when it is gone or never here (its position is loaded without it, below
    /// the floor or the room's start) or newer than the room is caught up to. A window loads
    /// the records from the message on, so a later edit, delete or reaction of it in the hole
    /// above shows only once the hole is filled.
    public func reveal(_ messageID: LogID, in roomID: String) async throws -> Bool {
        try await open(roomID)
        func shown() -> Bool { timeline(roomID).contains { $0.messageID == messageID } }
        if shown() { return true }
        guard let state = histories[roomID], !state.coverage.holds(messageID), let newest = state.coverage.newest, messageID <= newest.upper,
              let above = state.coverage.span(above: messageID), let before = above.lower.predecessor else { return false }
        if let floor = store.floor(of: roomID), messageID < floor { return false }
        if let oldest = state.coverage.oldest, messageID < oldest.lower, !state.more { return false }
        try await page(roomID, PageRequest(after: messageID, before: before, limit: environment.pageSize))
        return shown()
    }

    /// One page by its bounds, from what the device keeps while a kept span holds the position the
    /// page starts from (`after`, else `before`), then from the server (apron-web's `olderPage`),
    /// applied to the room's coverage. A device page says more lies in its direction while the
    /// kept span has more, or anything lies beyond the span: another kept span, or the server's
    /// older records.
    private func page(_ roomID: String, _ request: PageRequest) async throws {
        if let cover = keptCoverage[roomID], let anchor = request.after ?? request.before, let span = cover.spans.first(where: { $0.holds(anchor) }) {
            let log = kept.logEntries(of: roomID).filter { span.holds($0.logID) }
            let before = min(request.before ?? span.upper, span.upper)
            let (slice, more) = LogEntry.slice(log, after: request.after, before: before, limit: request.limit)
            if let first = slice.first, let last = slice.last {
                store.apply(Records(entries: slice))
                let beyond = request.after == nil ? cover.spans.first != span || cover.older : request.before.map { $0 > span.upper } ?? true
                histories[roomID]?.receive(HistoryPage(firstLogID: first.logID, lastLogID: last.logID, more: more || beyond), for: request)
                return
            }
            if request.after == nil, cover.spans.first == span, !cover.older {
                histories[roomID]?.more = false
                return
            }
        }
        let page = try await history(request.params(room: roomID))
        histories[roomID]?.receive(page, for: request)
    }

    /// After a sign-in, pages each opened room forward from its checkpoint until `more` is false.
    private func catchUp(on connection: Connection, listed: Bool) async {
        let ordered = openedRooms
        // The joined listing says how far each room's log goes: one no further than its checkpoint
        // has nothing new and is not asked about (#200). Without this sign-in's listing, the heads
        // known are an earlier connection's, and every room is asked.
        var behind: [String: LogID] = [:]
        for roomID in ordered {
            guard let checkpoint = histories[roomID]?.checkpoint else { continue }
            if listed, let head = store.latestLogID(of: roomID), head <= checkpoint {
                histories[roomID]?.isLive = true
            } else {
                behind[roomID] = checkpoint
            }
        }
        if !joinedHistoryUnsupported, server?.has("rooms") == true, let plan = JoinedCatchUp.plan(behind, now: environment.now()),
           await catchUpTogether(plan, on: connection) {
            for roomID in plan.rooms { histories[roomID]?.isLive = true }
        }
        var wait: Duration?
        for roomID in ordered {
            if isBehind(roomID), let refused = await pageForward(roomID, on: connection) { wait = max(wait ?? refused, refused) }
            await listThreads(of: roomID, on: connection)
        }
        if let wait { goOn(after: wait, on: connection) }
    }

    /// The rooms opened, those on screen first: the order they catch up in.
    private var openedRooms: [String] {
        let rooms = histories.keys.sorted(by: codePointLess)
        return rooms.filter(onScreen.contains) + rooms.filter { !onScreen.contains($0) }
    }

    /// A room opened before whose catch-up has not reached the head on this connection.
    private func isBehind(_ roomID: String) -> Bool {
        histories[roomID]?.isLive == false && histories[roomID]?.checkpoint != nil
    }

    /// Pages a room forward from its checkpoint until `more` is false, then marks it live. Each
    /// page moves the newest span's upper edge to its last record, so a drop between pages leaves
    /// the checkpoint where the records end, not at the head. A page refused for a wait
    /// (`retry_after`, §1.1) is not a failure (the wire fixtures' "Refused for a wait"): the pages
    /// applied stand, the room stays behind so live records do not move its checkpoint past what
    /// is missing, and the wait comes back for the room to go on from there once it is over. A
    /// page that fails otherwise, refused or without the bounds to place it, leaves the room
    /// behind as well (`catchUpFailed`), to go on at the next room record past its checkpoint.
    private func pageForward(_ roomID: String, on connection: Connection) async -> Duration? {
        while let checkpoint = histories[roomID]?.checkpoint, let after = checkpoint.successor {
            let request = PageRequest(after: after, limit: 200)
            let page: HistoryPage
            do {
                page = try await history(request.params(room: roomID), on: connection)
            } catch let error as RPCError where error.retryAfter != nil {
                return error.retryAfter
            } catch {
                histories[roomID]?.catchUpFailed = true
                return nil
            }
            guard page.more || page.lastLogID != nil || page.latestLogID != nil else {
                histories[roomID]?.catchUpFailed = true
                return nil
            }
            histories[roomID]?.receive(page, for: request)
            guard page.more, histories[roomID]?.checkpoint != checkpoint else { break }
        }
        histories[roomID]?.isLive = true
        histories[roomID]?.catchUpFailed = false
        return nil
    }

    /// Once a wait that stopped catch-up is over, the rooms still behind go on from their
    /// checkpoints on the same connection, as apron-web's `endLimit`, and wait again if refused.
    private func goOn(after wait: Duration, on connection: Connection) {
        let sleep = environment.sleep
        Task { [weak self] in
            guard (try? await sleep(wait)) != nil, let self else { return }
            var again: Duration?
            for roomID in self.openedRooms where self.connection === connection && self.status == .signedIn {
                guard self.isBehind(roomID), let refused = await self.pageForward(roomID, on: connection) else { continue }
                again = max(again ?? refused, refused)
            }
            if let again, self.connection === connection { self.goOn(after: again, on: connection) }
        }
    }

    /// Whether a sign-in has listed this account's rooms, or tried to, since the session began.
    public private(set) var roomsListed = false

    /// Coming up with nothing to show yet, as apron-web's `starting`: connecting or signing in, or
    /// signed in before the joined listing is in, while no problem has shown. Lists and the
    /// timeline show placeholders in place of "No room open".
    public var isStarting: Bool {
        guard !roomsListed else { return false }
        if status == .signedIn { return true }
        return ConnectionState(status).map { !$0.isProblem } ?? false
    }

    /// What a placeholder says while the session comes up (apron-web's NoRoom).
    public var startingWords: String { status == .signedIn ? "Loading messages…" : "Connecting…" }

    /// The server answered a `history` without `room_id` with `unsupported`: rooms catch up one by
    /// one on it from then on.
    @ObservationIgnored private var joinedHistoryUnsupported = false

    /// Pages the joined rooms' log as one from just after `plan.position` (§4.3), the first page
    /// fixing the head. Each page moves every planned room's checkpoint to its last record, so
    /// whatever ends this early (`unsupported`, an error, a wait, a log that starts past the
    /// position, the page limit) leaves each room to go on by itself from there, after a wait
    /// once it is over (`goOn`). True when the rooms are complete up to the head.
    private func catchUpTogether(_ plan: JoinedCatchUp, on connection: Connection) async -> Bool {
        guard var after = plan.position.successor else { return false }
        var head: LogID?
        for _ in 0 ..< JoinedCatchUp.pageLimit {
            var params: [String: JSONValue] = ["after": after.json, "limit": 200]
            if let head { params["before"] = head.json }
            let result: JSONValue
            do {
                result = try await ask("history", .object(params), on: connection)
            } catch let error as RPCError {
                if error.code == RPCError.Code.unsupported { joinedHistoryUnsupported = true }
                return false
            } catch {
                return false
            }
            let page = HistoryPage(result)
            if let floor = page.floor, floor > after { return false }
            guard let pageHead = head ?? page.latestLogID else { return false }
            head = pageHead
            install(Records(historyResult: result))
            guard page.more else {
                advance(plan, through: pageHead)
                return true
            }
            guard let last = page.lastLogID, last >= after, last < pageHead, let next = last.successor else { return false }
            advance(plan, through: last)
            after = next
        }
        return false
    }

    /// The joined rooms' log is in up to `through`: each planned room complete up to the plan's
    /// position is now complete up to there.
    private func advance(_ plan: JoinedCatchUp, through: LogID) {
        for roomID in plan.rooms {
            guard let checkpoint = histories[roomID]?.checkpoint, checkpoint >= plan.position else { continue }
            histories[roomID]?.coverage.advance(to: through)
        }
    }

    private func history(_ params: JSONValue, on connection: Connection? = nil) async throws -> HistoryPage {
        guard let connection = connection ?? self.connection else { throw Failure.notConnected }
        let result = try await ask("history", params, on: connection)
        install(Records(historyResult: result))
        let page = HistoryPage(result)
        if let roomID = params["room_id"]?.stringValue, let floor = page.floor { raiseFloor(of: roomID, to: floor) }
        if let roomID = params["room_id"]?.stringValue, let latest = page.latestLogID {
            store.noteLatest(of: roomID, latest)
            kept.noteLatest(of: roomID, latest)
            noteFirstSight([roomID])
        }
        return page
    }

    /// Whether older history may still be loaded: a page is loaded and its history has not ended.
    public func canLoadOlder(_ roomID: String) -> Bool {
        histories[roomID]?.olderBefore != nil && historyEnd(of: roomID) == nil
    }

    /// Why the room's loaded history goes no further back, or nil while it may (or before its
    /// first page).
    public func historyEnd(of roomID: String) -> HistoryEnd? {
        guard let state = histories[roomID] else { return nil }
        // Kept while the account is a guest; signed in, even keeping this session's rooms (a
        // guest's passkey becomes an account), it pages on.
        if state.olderNeedsSignIn, isGuest { return .signInForOlder }
        if !state.more { return .reachedStart }
        if let before = state.olderBefore, let floor = store.floor(of: roomID), before < floor { return .retentionFloor }
        return nil
    }

    /// Whether the server holds older records than those loaded, loadable or not.
    public func hasOlder(_ roomID: String) -> Bool {
        canLoadOlder(roomID) || historyEnd(of: roomID) == .signInForOlder
    }

    /// Shows what the device kept of this account's history before the connection signs in, as
    /// apron-web's `ChatClient.restore`: the rooms, users and joined set, each restored room's
    /// newest entries, and its checkpoint, so the sign-in's catch-up goes on from there. False,
    /// changing nothing, once the session holds anything of its own.
    @discardableResult
    func adopt(_ restore: KeptRestore, as account: String? = nil) -> Bool {
        guard you == nil || (account != nil && you?.userID == account), histories.isEmpty, store == ReplayStore(),
              (account ?? record.account?.userID) == restore.you.userID else { return false }
        you = restore.you
        keptSignIn = true
        for user in restore.users { users.merge(user) }
        joinedRoomIDs = restore.joined
        kept = restore.kept
        store.apply(restore.listing)
        for (room, delivery) in restore.listing.rooms {
            if let floor = delivery.floor { store.raiseFloor(of: room.roomID, to: floor) }
        }
        for (roomID, room) in restore.rooms {
            store.apply(Records(entries: room.window))
            histories[roomID] = room.history
            keptCoverage[roomID] = room.sync
            caughtUp[roomID] = room.sync.caughtUpAt
        }
        readPositions = positions.positions(server: record.id, user: restore.you.userID)
        placeNewRooms()
        noteFirstSight(store.roomIDs)
        return true
    }

    // MARK: Operations

    /// Posts plain text (§3.5.1), or with capability `command` runs a command (§4.1): text that
    /// starts with `/` goes as a `command`, and `//` sends a message that starts with `/`. Returns
    /// the new `message_id`, or nil for a command or when the server logged nothing. A post into a
    /// room this user has not joined joins it first, or the message would never come back (§4.2.2).
    ///
    /// Each attachment goes as an `upload` embed titled with its name (§4.8.4), and is written to
    /// the `write_url` the result lists for it once the result arrives. The writes run on their
    /// own; `uploadProgress` follows them, and a failed one comes back as a Not sent item in the
    /// outbox, since the server drops the embed from the message (§4.8.3).
    @discardableResult
    public func send(_ text: String, in roomID: String, replyTo: LogID? = nil, mentions: [String] = [], links: [Embed] = [],
                     attachments: [Attachment] = [], id: String? = nil, sharesText: Bool = false) async throws -> LogID? {
        let draft = Draft(text: text, commands: server?.has("command") == true)
        if !draft.isCommand {
            try await joinFirst(roomID)
            sentMessage(in: roomID)
        }
        var params = Self.messageParams(draft.text, in: roomID, replyTo: replyTo, mentions: mentions, links: links, attachments: attachments)
        if sharesText, !draft.isCommand, server?.has("ext:editors") == true { params["ext"] = Editors.sharedText }
        let result = try await request(draft.isCommand ? "command" : "message", .object(params), id: id)
        startWrites(for: attachments, listedIn: result, roomID: roomID)
        return draft.isCommand ? nil : LogID(result["message_id"])
    }

    /// A `message` request's params for `text` as it is to be logged, read as nothing else.
    static func messageParams(_ text: String, in roomID: String, replyTo: LogID?, mentions: [String], links: [Embed],
                              attachments: [Attachment]) -> [String: JSONValue] {
        var body: [String: JSONValue] = ["text": .string(text), "format": "markdown"]
        if !mentions.isEmpty { body["mentions"] = .array(mentions.map(JSONValue.string)) }
        let embeds = links.map(\.json) + attachments.map(uploadEmbed)
        if !embeds.isEmpty { body["embeds"] = .array(embeds) }
        var params: [String: JSONValue] = ["room_id": .string(roomID), "body": .object(body)]
        if let replyTo { params["reply_to"] = ["message_id": replyTo.json] }
        return params
    }

    /// Asks the server which commands this user may run: once a connection, and again only when
    /// `you` or its roles change, or when `again`. A server with `ext:command_list` (and `command`)
    /// lists them as data. Elsewhere `/help` is sent in `roomID` and its `~private` notice read
    /// (`CommandHelp`): that notice comes before the result (§1), and this one is kept out of
    /// `notices`, since the first `/help` list in `roomID` after the request is its answer. A
    /// `/help` the user sends shows, and refreshes a list read from `/help` too.
    public func loadCommands(in roomID: String, again: Bool = false) async {
        guard connection != nil, status == .signedIn, let asker = commandsAsker, again || commandsAskedAs != asker else { return }
        commandsAskedAs = asker
        if listsCommands {
            do {
                let result = try await request("ext:command_list", [:])
                // An answer for another connection or account is not this user's list (`ext:command_list`: one `user_id`).
                guard commandsAsker == asker else { return }
                guard let listed = CommandList.commands(in: result) else { throw RPCError(code: RPCError.Code.invalidParams, message: "No commands") }
                commands = ServerCommands(commands: listed, listed: true)
                commandListFailed = false
            } catch {
                if commandsAsker == asker {
                    commandsAskedAs = nil
                    commandListFailed = true
                }
            }
            return
        }
        commandsNoticeAwaited = roomID
        let params: JSONValue = ["room_id": .string(roomID), "body": ["text": "/help", "format": "plain"]]
        do {
            _ = try await request("command", params)
        } catch {
            if connectionNumber == asker.connection, commandsNoticeAwaited == roomID { commandsNoticeAwaited = nil }
        }
    }

    /// The server lists its commands as data (`ext:command_list`, which needs `command`).
    public var listsCommands: Bool { server?.has("ext:command_list") == true && server?.has("command") == true }

    private struct CommandsAsker: Equatable {
        var connection: Int
        var userID: String
        var roles: [String]
    }

    private var commandsAsker: CommandsAsker? {
        guard let you else { return nil }
        return CommandsAsker(connection: connectionNumber, userID: you.userID, roles: you.roles.sorted())
    }

    /// Composer text as §4.1 reads it. Without capability `command` every text is a message as
    /// written, as apron-web's `composerAction`.
    public struct Draft: Hashable, Sendable {
        /// The text to send: a `//` message loses its first slash.
        public var text: String
        public var isCommand: Bool

        public init(text: String, commands: Bool = true) {
            if !commands {
                self.text = text
                isCommand = false
            } else if text.hasPrefix("//") {
                self.text = String(text.dropFirst())
                isCommand = false
            } else {
                self.text = text
                isCommand = text.hasPrefix("/")
            }
        }
    }

    // MARK: Outbox

    /// What you did that waits for the server, in the order you did it (`ServerSession+Queue`).
    public internal(set) var outbox: [QueuedAction] = [] {
        didSet { if outbox != oldValue { saveOutbox() } }
    }
    /// The outbox's last save failed, so what waits may not outlive this launch. Each change, and
    /// `stop`, tries again.
    public internal(set) var outboxNotKept = false
    /// The outbox file was there but couldn't be read, so it was set aside unsent (`OutboxFile.read`).
    public internal(set) var outboxUnreadable = false
    /// The action whose Discard or Retry the device couldn't save, and which it was, until the
    /// outbox is next saved.
    public internal(set) var unkept: (action: String, change: String)?
    @ObservationIgnored var drainingOutbox = false
    /// The queued action whose request awaits its result: for a message, the one an echo from you can be.
    @ObservationIgnored var inFlight: String?
    /// Where the outbox is kept, or nil to keep it in memory only.
    @ObservationIgnored let outboxFile: OutboxFile?
    /// `you` came from history kept for the saved account, so this launch signs back in as it.
    @ObservationIgnored var keptSignIn = false

    /// An edit shown before the server echoes it: what the save sent, over the stored snapshot it
    /// was made from, until a snapshot past `base` arrives or the request fails.
    public struct PendingEdit: Hashable, Sendable {
        public var base: LogID
        public var shown: MessageSnapshot
    }

    /// Edits sent and not yet echoed, by `message_id`; `timeline` shows them in the stored
    /// snapshots' place.
    public internal(set) var pendingEdits: [LogID: PendingEdit] = [:]

    /// Saves an edit: the new text and who it mentions, and the embeds and reply it keeps,
    /// sending every other client field again (§4.4). A save replaces `body.mentions`, and the
    /// server notifies only the users it adds (§3.5.5).
    /// Someone else's message that shares its text with you (`ext:editors`) saves the text alone.
    public func edit(_ edit: MessageEdit, text: String, mentions: [String]) async throws {
        if maySaveSharedText(edit.message) {
            var snapshot = edit.message
            snapshot.body = edit.message.body?.objectValue.map { body in .object(body.merging(["text": .string(text)]) { $1 }) }
            try await save(snapshot, in: edit.message.roomID, textOnly: true)
            return
        }
        try await save(edit.saved(text: text, mentions: mentions), in: edit.message.roomID)
    }

    /// Saves your message without its reply reference, as apron-web's Remove reply reference.
    public func removeReply(from message: MessageSnapshot) async throws {
        var snapshot = message
        snapshot.replyTo = nil
        try await save(snapshot, in: message.roomID)
    }

    /// Sends a save that keeps the message in its room, showing it at once (`pendingEdits`) and
    /// taking it back if the server refuses it or the connection drops first. `textOnly` sends
    /// `body.text` alone, an editor's save of someone else's shared text (`ext:editors`).
    func save(_ snapshot: MessageSnapshot, in roomID: String, textOnly: Bool = false) async throws {
        guard !queuesNow else {
            guard offers("edit") else { throw Failure.unsupported(capability: "edit") }
            var saved = snapshot
            saved.roomID = roomID
            return try enqueue(.edit(saved, textOnly: textOnly))
        }
        try require("edit")
        let stored = store.message(snapshot.messageID)
        if let stored { pendingEdits[snapshot.messageID] = PendingEdit(base: stored.logID, shown: snapshot) }
        let params: [String: JSONValue] = textOnly
            ? ["message_id": snapshot.messageID.json, "room_id": .string(roomID), "body": ["text": snapshot.body?["text"] ?? ""]]
            : saveParams(snapshot, in: roomID)
        do {
            _ = try await request("message", .object(params))
        } catch {
            if pendingEdits[snapshot.messageID]?.shown == snapshot { pendingEdits[snapshot.messageID] = nil }
            throw error
        }
    }

    /// A snapshot newer than the one an edit was made from is its echo, or a later save that
    /// supersedes it either way.
    private func settleEdits(_ messages: [MessageSnapshot]) {
        for message in messages {
            guard let edit = pendingEdits[message.messageID], let stored = store.message(message.messageID), stored.logID > edit.base else { continue }
            pendingEdits[message.messageID] = nil
        }
    }

    /// Moves a message to another room (§4.4): a save with the new `room_id` and every other
    /// client field as stored, which is all Cloudflare's demo accepts from a user moving someone
    /// else's message.
    public func move(_ message: MessageSnapshot, to roomID: String) async throws {
        try require("edit")
        _ = try await request("message", .object(saveParams(message, in: roomID)))
    }

    /// A save of `message` in `roomID` (§4.4 replaces the client fields): its `body`, `reply_to`
    /// and `ext` as stored.
    func saveParams(_ message: MessageSnapshot, in roomID: String) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["message_id": message.messageID.json, "room_id": .string(roomID)]
        params["body"] = message.body
        params["reply_to"] = message.replyTo.map { ["message_id": $0.json] }
        // Only to a server that keeps `ext` (as apron-web's `hasCap('ext')`); elsewhere it was never stored.
        if server?.has("ext") == true { params["ext"] = message.ext }
        return params
    }

    /// What this user may do: `you.ext.permissions` under capability `ext:permissions`
    /// (EXTENSIONS.md). Read from `you` only. Without the capability, what PROTOCOL.md allows, as
    /// apron-web's `CORE_PERMISSIONS`: any member may ask to add others to any room (§4.2.2), and
    /// the server's refusal shows.
    public var permissions: Permissions {
        guard server?.has("ext:permissions") == true else { return Permissions.core }
        return Permissions(you?.json["ext"]?["permissions"])
    }

    /// Whether to offer creating a top-level room. A server that tells each user what they may do
    /// (`ext:permissions`, as Cloudflare's demo) lets only admins and moderators create one;
    /// elsewhere anyone may. Threads are open to everyone who may post.
    public var mayCreateRooms: Bool {
        guard server?.has("ext:permissions") == true else { return true }
        return !Set(you?.roles ?? []).isDisjoint(with: ["admin", "mod", "moderator"])
    }

    /// Whether this user may move the message: their own, or anyone's with `move_any`.
    public func mayMove(_ message: MessageSnapshot) -> Bool {
        guard status == .signedIn, server?.has("edit") == true, mayWrite, !message.isTombstone else { return false }
        return isYou(message.from.userID) || permissions.moveAny
    }

    /// Where a message may move: into a thread of its room, or out of a thread to the room it
    /// belongs to or another of that room's threads, as apron-web offers.
    public func moveDestinations(for message: MessageSnapshot) -> [String] {
        let family = store.room(message.roomID)?.parentRoomID ?? message.roomID
        let threads = store.roomIDs.filter { store.room($0)?.parentRoomID == family }
            .sorted { codePointLess(title(of: $0), title(of: $1)) }
        return ([family] + threads).filter { $0 != message.roomID }
    }

    public func delete(_ message: MessageSnapshot) async throws {
        guard !queuesNow else {
            guard offers("edit") else { throw Failure.unsupported(capability: "edit") }
            return try enqueue(.delete(message))
        }
        try require("edit")
        _ = try await request("message", ["message_id": message.messageID.json, "room_id": .string(message.roomID), "deleted": true])
    }

    /// Adds the entry to this user's set on the message, or removes it when present, comparing
    /// entries without U+FE0F (§4.7). In a room this user only reads, joins it first: the server
    /// keeps the reaction either way but sends it back only to members (apron-web #378).
    /// Away, or behind what waits, the new set joins the outbox, built on the one waiting.
    public func toggleReaction(_ emoji: String, on messageID: LogID) async throws {
        let queues = queuesNow
        guard queues ? offers("reactions") : server?.has("reactions") == true else { throw Failure.unsupported(capability: "reactions") }
        guard let you else { throw Failure.notSignedIn }
        var mine = (shownReactions(on: messageID) ?? []).filter { $0.userIDs.contains(you.userID) }.map(\.emoji)
        let key = ReactionEntry.key(emoji)
        if let index = mine.firstIndex(where: { ReactionEntry.key($0) == key }) { mine.remove(at: index) } else { mine.append(emoji) }
        if queues, let roomID = store.message(messageID)?.roomID { return try enqueue(.reactions(on: messageID, in: roomID, emojis: mine)) }
        if let roomID = store.message(messageID)?.roomID { try await joinFirst(roomID) }
        _ = try await request("reactions", ["message_id": messageID.json, "emojis": .array(mine.map(JSONValue.string))])
    }

    /// Joins `roomID` before writing there when this user has not: writing needs no membership
    /// (§4.2.2), but only members get the broadcast back.
    func joinFirst(_ roomID: String) async throws {
        guard !joinedRoomIDs.contains(roomID), server?.has("rooms") == true, connection != nil, status == .signedIn else { return }
        try await joinNow(roomID)
    }

    public func join(_ roomID: String) async throws {
        guard !queuesNow else {
            guard offers("rooms") else { throw Failure.unsupported(capability: "rooms") }
            return try enqueue(.join(roomID))
        }
        try await joinNow(roomID)
    }

    private func joinNow(_ roomID: String) async throws {
        try require("rooms")
        arrivals.mine(roomID)
        _ = try await request("room_join", ["room_id": .string(roomID)])
    }

    public func leave(_ roomID: String) async throws {
        guard !queuesNow else {
            guard offers("rooms") else { throw Failure.unsupported(capability: "rooms") }
            return try enqueue(.leave(roomID))
        }
        try require("rooms")
        _ = try await request("room_leave", ["room_id": .string(roomID)])
    }

    /// Creates a room, or a thread when `parentRoomID` is set (§4.2.4), its description left out
    /// when blank. A thread is never sent `private`: it takes its room's. A room asked for as
    /// private, or a thread of a private room, is checked once its record arrives: one the server
    /// made visible to others throws, and stays joined to leave. Returns its `room_id`.
    @discardableResult
    /// Away, or behind what waits, one that needs no privacy check joins the outbox, and this
    /// returns nil; one that does needs the connection.
    public func createRoom(title: String, description: String = "", parentRoomID: String? = nil, isPrivate: Bool = false) async throws -> String? {
        if queuesNow, !(parentRoomID.map(self.isPrivate) ?? isPrivate) {
            guard offers("rooms") else { throw Failure.unsupported(capability: "rooms") }
            let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
            try enqueue(.createRoom(title: title, description: trimmed.isEmpty ? nil : trimmed, parent: parentRoomID))
            return nil
        }
        var params: [String: JSONValue] = ["title": .string(title)]
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty { params["description"] = .string(description) }
        if let parentRoomID { params["parent_room_id"] = .string(parentRoomID) }
        if isPrivate, parentRoomID == nil { params["private"] = true }
        let roomID: String
        do {
            roomID = try await createRoom(params)
        } catch let error as RPCError where error.code == RPCError.Code.unsupported && isPrivate && parentRoomID == nil {
            throw PrivateRoomError.noPrivateRoomsUncheck
        }
        let checks = parentRoomID.map(self.isPrivate) ?? isPrivate
        guard checks else { return roomID }
        guard let room = await record(of: roomID) else { throw PrivateRoomError.neverArrived }
        if room.isPrivate != true {
            throw parentRoomID == nil ? PrivateRoomError.notPrivate(title: title.nilIfEmpty) : PrivateRoomError.threadNotPrivate
        }
        return roomID
    }

    /// The visible rooms this user has not joined (§4.2.1), installed as records, with their
    /// members, as apron-web lists them: Browse Rooms counts them (`memberTotal`).
    public func listUnjoinedRooms() async throws -> [String] {
        try require("rooms")
        let result = try await request("room_list", ["filter": "not_joined", "members": true])
        install(Records(roomListResult: result))
        return (result["not_joined"]?.arrayValue ?? []).compactMap { $0["room_id"]?.stringValue }
    }

    func require(_ capability: String) throws {
        guard server?.has(capability) == true else { throw Failure.unsupported(capability: capability) }
    }

    /// Sends a notification on the open connection, if there is one; nothing answers it.
    func notify(_ method: String, _ params: JSONValue) async {
        try? await connection?.notify(method, params: params)
    }

    func request(_ method: String, _ params: JSONValue, id: String? = nil) async throws -> JSONValue {
        guard let connection else { throw Failure.notConnected }
        guard status == .signedIn else { throw Failure.notSignedIn }
        return try await ask(method, params, id: id, on: connection)
    }

    // MARK: Reading

    /// The room's messages as the timeline shows them: deleted ones are left out, and an edit
    /// sent and not yet echoed, or waiting in the outbox, shows as it will read (`pendingEdits`). The store keeps the tombstones and
    /// the stored snapshots for the replay rule and the projection.
    public func timeline(_ roomID: String) -> [MessageSnapshot] {
        let shown = store.messages(in: roomID).filter { !$0.isTombstone }
        let edits = outbox.contains { $0.target != nil }
        guard !pendingEdits.isEmpty || edits else { return shown }
        return shown.map { pendingEdits[$0.messageID]?.shown ?? (edits ? queuedEdit(of: $0.messageID) : nil) ?? $0 }
    }

    public func displayName(for user: UserObject) -> String { users.displayName(for: user) }

    /// A user's roles from the kept user object, else from the object given (a message's `from`).
    public func roles(of user: UserObject) -> [String] {
        users.user(user.userID).flatMap(UserObject.init)?.roles ?? user.roles
    }

    /// This user read the room through `messageID`, as apron-web's `markRead` and `readPositions.read`: the position
    /// kept on this device moves forward, and with capability `activity` so does the read cursor,
    /// which goes to the server (§4.6) when it keeps cursors, for this user's other devices.
    /// Neither ever moves back. A room's cursor goes at most once a `readCursorInterval`; one
    /// that moves sooner goes when the interval is up, as the newest then. Only an account's goes,
    /// as apron-web's since #187 (a guest's is dropped by the server), and none in a private room
    /// where Read Receipts are off and the server would show it (`withholdsRead`).
    /// Away, the position moves here and the cursor goes at the next sign-in (`sendCursorsReadAway`).
    public func markRead(_ roomID: String, through messageID: LogID) async {
        if isAway { advancePosition(roomID, to: messageID) }
        guard status == .signedIn, let server, connection != nil, you != nil else { return }
        advancePosition(roomID, to: messageID)
        guard server.has("activity"), readCursors[roomID].map({ $0 < messageID }) ?? true else { return }
        readCursors[roomID] = messageID
        guard server.keepsReadCursors, resumable, !withholdsRead(roomID), !cursorsWaiting.contains(roomID) else { return }
        if let last = cursorSentAt[roomID] {
            let wait = environment.readCursorInterval - (ContinuousClock.now - last)
            if wait > .zero {
                cursorsWaiting.insert(roomID)
                try? await Task.sleep(for: wait)
                cursorsWaiting.remove(roomID)
            }
        }
        guard status == .signedIn, let connection, let cursor = readCursors[roomID], readSent[roomID] != cursor else { return }
        await sendCursor(cursor, in: roomID, on: connection)
    }

    /// Rooms read further here than the server's cursor says, as while away, send their cursor
    /// once signed in: the server's cursors have come with the sign-in by now (§3.2.2).
    private func sendCursorsReadAway() {
        for (roomID, position) in readPositions where readCursors[roomID].map({ $0 < position }) ?? true {
            Task { await markRead(roomID, through: position) }
        }
    }

    /// Sends each cursor still waiting for its interval, as the app goes to the background.
    func flushReadCursors() async {
        guard status == .signedIn, let connection else { return }
        for roomID in cursorsWaiting.sorted(by: codePointLess) {
            guard let cursor = readCursors[roomID] else { continue }
            await sendCursor(cursor, in: roomID, on: connection)
        }
    }

    private func sendCursor(_ cursor: LogID, in roomID: String, on connection: Connection) async {
        guard !withholdsRead(roomID) else { return }
        cursorSentAt[roomID] = .now
        readSent[roomID] = cursor
        try? await connection.notify("activity", params: ["room_id": .string(roomID), "read_message_id": cursor.json])
    }

    /// When each room's cursor last went, and the rooms whose next one waits for the interval.
    @ObservationIgnored private var cursorSentAt: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var cursorsWaiting: Set<String> = []

    /// This user's cursor in `roomID` moved to `read`, on the server or on another device.
    private func advanceCursor(_ roomID: String, to read: LogID) {
        guard readCursors[roomID].map({ $0 < read }) ?? true else { return }
        readCursors[roomID] = read
        advancePosition(roomID, to: read)
    }

    /// The cursors `userID` sent before it was `you`: a server sends the account's own behind the
    /// `auth` result (§3.2.2, §4.6), and a notification can be applied before the result resumes
    /// the sign-in, so they were kept under their sender. Taken out of `readers`.
    private func takeReadCursors(of userID: String) -> [String: LogID] {
        var early: [String: LogID] = [:]
        for (roomID, cursors) in readers {
            guard let read = cursors[userID] else { continue }
            early[roomID] = read
            readers[roomID]?[userID] = nil
            if readers[roomID]?.isEmpty == true { readers[roomID] = nil }
        }
        return early
    }

    private func advancePosition(_ roomID: String, to messageID: LogID) {
        guard let you, readPositions[roomID].map({ $0 < messageID }) ?? true else { return }
        readPositions[roomID] = messageID
        positions.advance(roomID, to: messageID, server: record.id, user: you.userID)
    }

    /// How far this user has read a room, as apron-web's `readPositions.through`: the furthest
    /// of the position kept on this device, the server's cursor, and this user's newest loaded
    /// message, since one sent from another device says the room was read up to it, even if it
    /// was deleted since. Nil when nothing is known.
    public func readThrough(_ roomID: String) -> LogID? {
        guard you != nil else { return nil }
        let newestOwn = store.messages(in: roomID).last { isYou($0.from.userID) }?.messageID
        return [readPositions[roomID], readCursors[roomID], newestOwn].compactMap { $0 }.max()
    }

    /// The message the New line goes before, as the web's `newDividerBefore`: the first shown
    /// message after `after`, where you had read when the visit opened. None when that message is
    /// your own, or when the log between `after` and it is not all loaded (older pages still to
    /// load below, or a hole between two spans), since the first unread one may be in there.
    public func newLine(in roomID: String, after: LogID?) -> LogID? {
        guard let after else { return nil }
        for message in store.messages(in: roomID) where message.messageID > after {
            guard isComplete(roomID, from: after, through: message.messageID) else { return nil }
            if message.isTombstone { continue }
            return isYou(message.from.userID) ? nil : message.messageID
        }
        return nil
    }

    /// Whether every record from `from` through `to` is loaded: both lie in one span (a live
    /// record past the checkpoint counts with the newest), or `from` is below the oldest span and
    /// nothing older is left to load. A room never opened holds only what came live, and nothing
    /// older is loadable.
    func isComplete(_ roomID: String, from: LogID, through to: LogID) -> Bool {
        guard let state = histories[roomID] else { return !hasOlder(roomID) }
        let spans = state.coverage.spans
        guard let newest = spans.last, let index = state.coverage.index(holding: to) ?? (to > newest.upper ? spans.count - 1 : nil) else { return false }
        if from >= spans[index].lower { return true }
        return index == 0 && !hasOlder(roomID)
    }

    /// Loaded messages from others after `readThrough`, or all of them when nothing is known; in
    /// a room someone added you to, only those after your join (`joinFloor`).
    public func unreadCount(in roomID: String) -> Int {
        guard you != nil else { return 0 }
        let read = [readThrough(roomID), joinFloor(of: roomID)].compactMap { $0 }.max()
        return timeline(roomID).count { message in
            !isYou(message.from.userID) && read.map { $0 < message.messageID } ?? true
        }
    }

    /// Your latest join of a room someone added you to, as apron-web's `joinOf`: the `log_id` of
    /// the newest loaded membership record naming you, when it joins you. Nil for a room you
    /// joined yourself, or before that record loads.
    public func joinFloor(of roomID: String) -> LogID? {
        guard addedTo.contains(roomID) else { return nil }
        for record in store.membershipLog(of: roomID).reversed() {
            if let entry = record.entries.first(where: { isYou($0.user.userID) }) { return entry.joined ? record.logID : nil }
        }
        return nil
    }

    /// A room's title; a thread without one is "Untitled", an untitled private room is named for
    /// its members (`PeopleTitle`), and another room is its `room_id`.
    public func title(of roomID: String) -> String {
        if isUntitled(roomID) { return "Untitled" }
        if isNamedForMembers(roomID) { return membersTitle(roomID) }
        return TextDirection.withoutOverrides(store.room(roomID)?.title?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? roomID)
    }

    /// The joined rooms in the order kept on this device (`RoomOrder`; those not placed yet by
    /// title, after the rest), each with the threads known under it, most recently active
    /// first (`ThreadList.byActivity`). A joined thread whose parent the user has not joined
    /// stands on its own. `threadList(of:open:)` picks which of them the list shows.
    public var roomTree: [RoomNode] {
        let known = store.roomIDs.compactMap { store.room($0) }
        let topLevel = known.filter { room in
            joinedRoomIDs.contains(room.roomID) && room.parentRoomID.map { !joinedRoomIDs.contains($0) } ?? true
        }
        return tree(of: topLevel)
    }

    /// The rooms list's Rooms: `roomTree` without the top-level private rooms, which Private lists.
    public var publicRoomTree: [RoomNode] { roomTree.filter { !isPrivateRoom($0.roomID) } }

    /// The rooms list's Private: the joined top-level private rooms (§4.2.4), most recently active
    /// first counting joined threads (apron-web #363), ties broken by the kept order.
    public var privateRoomTree: [RoomNode] {
        PrivateRooms.recentFirst(roomTree.filter { isPrivateRoom($0.roomID) }, latest: latestActivity(of:), isJoined: joinedRoomIDs.contains)
    }

    /// The newest `log_id` known in the room itself: its newest loaded message or the server's
    /// `latest_log_id`, whichever is newer; nil when neither is known.
    func latestActivity(of roomID: String) -> LogID? {
        [timeline(roomID).map(\.logID).max(), store.latestLogID(of: roomID)].compactMap { $0 }.max()
    }

    /// The room you are reading before joining, as the open room the rooms list shows under
    /// Other Rooms, as apron-web marks it open there (#192): `open` or the room of the thread
    /// `open` names, with its threads. Nil once joined, for a private room, or a thread whose
    /// room you have joined.
    public func readingNode(open: String?) -> RoomNode? {
        guard let record = open.flatMap(store.room) else { return nil }
        let room = record.parentRoomID.flatMap(store.room) ?? record
        guard room.parentRoomID == nil, !joinedRoomIDs.contains(room.roomID), !joinedRoomIDs.contains(record.roomID),
              room.isPrivate != true else { return nil }
        return tree(of: [room]).first
    }

    private func tree(of topLevel: [RoomRecord]) -> [RoomNode] {
        let known = store.roomIDs.compactMap { store.room($0) }
        let byTitle = topLevel.map(\.roomID).sorted { codePointLess(title(of: $0), title(of: $1)) }
        return RoomOrder.inOrder(byTitle, arrangementKey.map(roomArrangement.order) ?? []).map { roomID in
            let threads = known.filter { $0.parentRoomID == roomID }
                .map { ThreadList.Entry(id: $0.roomID, joined: false, activity: activity(of: $0.roomID), hasNews: false) }
                .sorted(by: ThreadList.byActivity)
            return RoomNode(roomID: roomID, threadIDs: threads.map(\.id))
        }
    }
}

public struct RoomNode: Hashable, Sendable, Identifiable {
    public var roomID: String
    public var threadIDs: [String]
    public var id: String { roomID }

    public init(roomID: String, threadIDs: [String]) {
        self.roomID = roomID
        self.threadIDs = threadIDs
    }
}

/// Why a room's history loads no further back (§4.3.2, §4.3.5).
public enum HistoryEnd: Hashable, Sendable {
    /// The server has nothing older: the room's first record, or the first it keeps.
    case reachedStart
    /// The next page would be below the retention floor.
    case retentionFloor
    /// The server has older records but refused a guest's page of them (`denied`): signed in,
    /// paging goes on.
    case signInForOlder
}

/// Paging state of one opened room (§4.3.2, §4.3.5): the spans of its log loaded, with the holes
/// between them, and what lies below the oldest.
public struct RoomHistory: Hashable, Sendable {
    /// What is loaded: the newest span ends at the checkpoint; a window loaded around an old
    /// message is a span of its own until the hole between them is filled.
    public internal(set) var coverage = Coverage()
    /// Whether the server has records below the oldest span (true until a page says otherwise).
    public internal(set) var more = true
    /// The page under way, if one is: at most one per room.
    public internal(set) var loading: HistoryLoad?
    /// A page back was refused to this guest (`HistoryEnd.signInForOlder`).
    var olderNeedsSignIn = false
    /// Whether live records arrive gaplessly, so they may move the checkpoint.
    var isLive = false
    /// Its catch-up's last page failed for another reason than a wait: it stays behind, not shown
    /// catching up, until a room record shows its head past the checkpoint.
    var catchUpFailed = false

    /// `before` of the next older page: the oldest span's lower edge − 1.
    public var olderBefore: LogID? { coverage.oldest?.lower.predecessor }
    /// The position through which the newest span is complete; catch-up pages forward from it.
    public var checkpoint: LogID? { coverage.newest?.upper }
    public var isLoading: Bool { loading != nil }

    /// Applies a page to the coverage as the request's bounds say (§4.3.2). Forward from `after`,
    /// the page holds every record from `after` through its `last_log_id`, or through `before`
    /// (else the log's head) when nothing more matches within the bounds. Back from `before`
    /// (else the head), it holds `first_log_id` through there, and its `more` says what lies
    /// below only when that is the oldest edge loaded. A page the coverage already holds changes
    /// nothing, so `loadOlder` and a window arriving in either order leave the same coverage.
    mutating func receive(_ page: HistoryPage, for request: PageRequest) {
        if let after = request.after {
            guard let through = page.more ? page.lastLogID : request.before ?? page.latestLogID ?? page.lastLogID, through >= after else { return }
            coverage.insert(LogSpan(after, through))
        } else {
            guard let upper = request.before ?? page.latestLogID else {
                more = false
                return
            }
            let lower = page.firstLogID.map { min($0, upper) } ?? upper
            let oldest = coverage.oldest?.lower
            coverage.insert(LogSpan(lower, upper))
            if oldest.map({ lower <= $0 }) ?? true { more = page.more }
        }
    }
}

/// One `history` request's bounds (§4.3.2): back from `before` (else the newest), or forward
/// from `after`, within `before` when given.
struct PageRequest: Hashable, Sendable {
    var after: LogID?
    var before: LogID?
    var limit: Int

    init(after: LogID? = nil, before: LogID? = nil, limit: Int) {
        self.after = after
        self.before = before
        self.limit = limit
    }

    func params(room roomID: String) -> JSONValue {
        var params: [String: JSONValue] = ["room_id": .string(roomID), "limit": .number(String(limit))]
        params["after"] = after?.json
        params["before"] = before?.json
        return .object(params)
    }
}

/// A page under way in a room: at the bottom edge of what is loaded, or into a hole from one side.
public enum HistoryLoad: Hashable, Sendable {
    case older
    case hole(LogSpan, Fill)
}

/// Which side a hole between two loaded spans is filled from.
public enum Fill: Hashable, Sendable {
    /// Down from the span above: `before` the hole's upper edge, as paging older does.
    case olderFromAbove
    /// Up from the span below: `after` the hole's lower edge and `before` its upper, so a page
    /// with nothing more within the bounds closes the hole.
    case newerFromBelow
}

private struct ThreadListing {
    var id: UUID
    var at: Date
    var task: Task<Int, Error>
}

struct HistoryPage {
    var firstLogID: LogID?
    var lastLogID: LogID?
    var more: Bool
    var latestLogID: LogID?
    var floor: LogID?

    init(firstLogID: LogID?, lastLogID: LogID? = nil, more: Bool) {
        self.firstLogID = firstLogID
        self.lastLogID = lastLogID
        self.more = more
    }

    init(_ result: JSONValue) {
        firstLogID = LogID(result["first_log_id"])
        lastLogID = LogID(result["last_log_id"])
        more = result["more"]?.boolValue ?? false
        latestLogID = LogID(result["latest_log_id"])
        floor = retentionFloor(result)
    }
}

extension RPCError {
    /// `data.retry_after` of a `retry_after` error, capped at a day.
    var retryAfter: Duration? {
        guard code == Code.retryAfter, let seconds = data?["retry_after"]?.doubleValue, seconds > 0 else { return nil }
        return .seconds(min(seconds, 86_400))
    }

    /// What a `retry_after` holds back (`data.ext.limits`, extension `ext:limits`): `read`,
    /// `write` or `upload`, or nil when it names none.
    var limitCategory: String? { data?["ext"]?["limits"]?.stringValue }
}

/// Resumes a continuation once, for whichever of the tasks racing to it comes first.
private final class FirstOf: Sendable {
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume() {
        continuation.withLock { $0.take() }?.resume()
    }
}
