import Foundation
import Observation

/// Every saved record and its session: one per account, so a server with two accounts is two
/// records at one `url`, two sessions and two sign-ins. The sessions share nothing but the token
/// store and this device's settings.
@MainActor
@Observable
public final class SessionStore {
    /// In the order saved. The accounts on one server are the records at its `url`
    /// (`accounts(on:)`), read by a scan: a handful of records, no index to keep.
    public private(set) var records: [ServerRecord] = []
    public private(set) var sessions: [UUID: ServerSession] = [:]
    /// The last error saving `servers.json`, for the UI to show.
    public private(set) var saveError: String?
    /// Reminders about messages on every server, kept beside `servers.json`.
    public let reminders: Reminders
    /// Where media loads from, on every server, kept beside `servers.json`.
    public let mediaSettings: MediaSettings
    /// The previews of drafts' links, one for every server, as apron-web keeps one per page.
    public let linkPreviews: DraftLinkPreviews
    /// The theme and mode on this device, kept beside `servers.json`.
    public let appearance: AppearanceSettings
    /// Every room's composer draft, kept beside `servers.json`, its files in `Staged`.
    public let drafts: Drafts
    /// The room and thread descriptions put away with their ×, kept beside `servers.json`.
    public let hiddenDescriptions: HiddenDescriptions
    /// Unsaved edits of rooms' and threads' titles and descriptions, kept beside `servers.json`.
    public let roomEdits: RoomEditDrafts
    /// The private rooms someone else added you to whose banner still shows, kept beside `servers.json`.
    public let addedRooms: AddedRooms
    /// The email and external proposals this device made, by `state`, kept beside `servers.json`.
    public let proposals: Proposals
    /// Each account's rooms list order and folded threads, kept beside `servers.json`.
    public let roomArrangement: RoomArrangement
    /// How far each account has seen the reactions to its messages, kept beside `servers.json`.
    public let seenReactions: SeenReactions
    /// Whether anyone attends the app, which every session tells its server (§4.5 `idle`).
    public let attention: Attention
    /// Read Receipts on this device, for every server, kept beside `servers.json`.
    public let receiptSettings: ReceiptSettings
    /// How long history is kept on this device, for every server, kept beside `servers.json`.
    public let historySettings: HistorySettings
    /// Where each server's history is kept (`History`, beside `servers.json`); nil keeps none.
    private let historyFiles: (any HistoryFiles)?

    private let serverStore: ServerStore?
    private let tokens: any TokenStore
    private let positions: any ReadPositionStore
    private let environment: ServerSession.Environment

    /// `serverStore` nil keeps the list, the read positions, the reminders and the drafts in memory
    /// only. A kept store sweeps staged files no draft holds.
    public init(serverStore: ServerStore?, tokens: any TokenStore, environment: ServerSession.Environment = .live,
                historyFiles: (any HistoryFiles)? = nil) {
        self.serverStore = serverStore
        self.tokens = tokens
        historySettings = HistorySettings(directory: serverStore?.directory)
        self.historyFiles = historyFiles ?? serverStore.map { FileHistoryFiles(directory: $0.directory) }
        historySettings.keptBytes = self.historyFiles?.sizes() ?? [:]
        positions = serverStore.map { FileReadPositionStore(directory: $0.directory) } ?? InMemoryReadPositionStore()
        reminders = Reminders(store: serverStore.map { FileReminderStore(directory: $0.directory) } ?? InMemoryReminderStore())
        mediaSettings = MediaSettings(directory: serverStore?.directory)
        receiptSettings = ReceiptSettings(directory: serverStore?.directory)
        linkPreviews = DraftLinkPreviews(fetch: environment.fetchLinkSite, now: environment.now)
        appearance = AppearanceSettings(directory: serverStore?.directory)
        hiddenDescriptions = HiddenDescriptions(directory: serverStore?.directory)
        roomEdits = RoomEditDrafts(directory: serverStore?.directory)
        addedRooms = AddedRooms(directory: serverStore?.directory)
        proposals = Proposals(directory: serverStore?.directory)
        roomArrangement = RoomArrangement(directory: serverStore?.directory)
        seenReactions = SeenReactions(directory: serverStore?.directory)
        if let directory = serverStore?.directory {
            drafts = Drafts(store: FileDraftStore(directory: directory), staging: directory.appending(path: "Staged", directoryHint: .isDirectory))
            drafts.pruneStaging()
        } else {
            drafts = Drafts()
        }
        self.environment = environment
        attention = Attention(now: environment.now)
        // Read Receipts back on: every server sends how far you read meanwhile.
        receiptSettings.onTurnedOn = { [weak self] in
            guard let self else { return }
            for session in sessions.values { Task { await session.readReceiptsTurnedOn() } }
        }
        attention.onChange = { [weak self] idle, inputAt in
            guard let self else { return }
            for session in sessions.values { session.setIdle(idle, inputAt: inputAt) }
        }
    }

    /// Loads the saved servers and starts a session for each.
    public func load() throws {
        guard let serverStore else { return }
        for record in try serverStore.load() where sessions[record.id] == nil {
            records.append(record)
            startSession(for: record)
        }
        sweepOrphans(in: serverStore.directory)
    }

    /// Deletes what a record no longer saved left behind: a move or a removal the app stopped
    /// partway through leaves the old id's queue, history and token, which no session loads.
    private func sweepOrphans(in directory: URL) {
        let saved = Set(records.map(\.id))
        let queued = (try? FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "Outbox").path(percentEncoded: false))) ?? []
        let ids = Set(queued.compactMap { UUID(uuidString: ($0 as NSString).deletingPathExtension) })
            .union((historyFiles?.sizes().keys).map { $0.map(\.server) } ?? [])
            .subtracting(saved)
        for id in ids {
            try? tokens.setToken(nil, for: id)
            Task { await forget(id) }
        }
    }

    public func session(for id: UUID) -> ServerSession? { sessions[id] }

    /// The saved accounts on the server at `url`, in the order saved.
    public func accounts(on url: URL) -> [ServerRecord] { records.filter { $0.url == url } }

    /// What to call a session where every saved record is listed: its server's name, and the
    /// account's after a dot where another saved record shares the server ("Home · Ada").
    public func heading(for session: ServerSession) -> String {
        let name = session.serverName
        guard accounts(on: session.record.url).count > 1, let account = session.accountName else { return name }
        return name + " · " + TextDirection.isolated(account)
    }

    /// Where a link that reached the app goes (`LinkRoute`): `preferred` is the open record, which
    /// a place link on its server takes when several accounts could; an account whose session
    /// can see the place (`placeCard`) comes before one that can't.
    public func route(_ link: ApronLink, preferred: UUID?, now: Date = Date()) -> LinkRoute? {
        LinkRoute(link, records: records, proposal: proposals.find(link.state, now: now), preferred: preferred,
                  sees: { [sessions] id in sessions[id]?.placeCard(link) != nil })
    }

    /// Keeps history this long from now on: what each server keeps is written again at once,
    /// within it, as apron-web's `setRetention` prunes.
    /// History's Clear All Users: deletes every account's kept history on every server; each
    /// signed-in session keeps what it has loaded again as it goes.
    public func clearAllKept() {
        for session in sessions.values { session.forgetKept(of: nil) }
        historyFiles?.remove(server: nil, userID: nil)
        historySettings.keptBytes = [:]
    }

    public func setRetention(_ retention: HistoryRetention) async {
        historySettings.update(retention)
        for session in sessions.values { await session.flushKept() }
    }

    @discardableResult
    public func add(_ record: ServerRecord) -> ServerSession {
        if let existing = sessions[record.id] { return existing }
        records.append(record)
        save()
        return startSession(for: record)
    }

    /// Adds the server, or saves changes to a saved one, and returns its session. A changed
    /// address or origin has reconnected by the time this returns, so a sign-in that follows
    /// never goes to the old one; a changed address is a new record, under the session returned.
    /// Throws when the old address's token can't be deleted, and then nothing changed.
    @discardableResult
    public func save(_ record: ServerRecord) async throws -> ServerSession {
        if let session = try await update(record) { return session }
        // A sheet's copy of a record that moved and was then removed is a new server here.
        let added = movedIDs[record.id] == nil ? record : ServerRecord(url: record.url, label: record.label, origin: record.origin)
        return add(added)
    }

    /// Saves an edited record and returns its session; a changed origin reconnects. A changed
    /// address is another server, so the record starts over under a new id (`move`).
    @discardableResult
    public func update(_ edited: ServerRecord) async throws -> ServerSession? {
        let id = movedIDs[edited.id] ?? edited.id
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let saved = records[index]
        if saved.url != edited.url { return try await move(at: index, to: edited) }
        guard saved.origin != edited.origin || saved.label != edited.label else { return sessions[id] }
        // A sheet edits a copy taken when it opened; who is signed in, and where passkeys last
        // worked, may have changed since, and the session owns them.
        var record = edited
        record.id = id
        if let live = sessions[id]?.record {
            record.account = live.account
            record.passkeyPageSince = live.passkeyPageSince
        }
        records[index] = record
        save()
        await sessions[id]?.update(record)
        return sessions[id]
    }

    /// A token goes only to the address it came from (§3.2.1), and the queued actions, kept
    /// history and drafts were the old server's. Keyed by a new id, none of it can reach the new
    /// address, even if the app stops before the old id's files are deleted. The old token goes
    /// first: if the Keychain refuses, nothing changes. No await comes before the record is
    /// swapped, so `index` still names it.
    private func move(at index: Int, to edited: ServerRecord) async throws -> ServerSession {
        let old = records[index]
        try tokens.setToken(nil, for: old.id)
        let record = ServerRecord(url: edited.url, label: edited.label, origin: edited.origin)
        records[index] = record
        save()
        movedIDs[old.id] = record.id
        for (from, to) in movedIDs where to == old.id { movedIDs[from] = record.id }
        let session = startSession(for: record)
        await forget(old.id)
        return session
    }

    /// Ids moved away from (`move`), to the record each became, for a sheet still holding a copy.
    private var movedIDs: [UUID: UUID] = [:]

    /// Stops the session and forgets the record: its token, kept history, read positions,
    /// reminders, drafts, the descriptions put away there, how its rooms list was arranged and the
    /// reactions seen there. Another account saved on the same server keeps all of its own.
    public func remove(_ id: UUID) async {
        await forget(id)
        records.removeAll { $0.id == id }
        try? tokens.setToken(nil, for: id)
        save()
    }

    /// Stops `id`'s session and deletes every file kept for it but the token and its record.
    private func forget(_ id: UUID) async {
        if let session = sessions.removeValue(forKey: id) {
            await session.stop()
            session.forgetKept(of: nil)
        }
        if let serverStore { OutboxFile(directory: serverStore.directory, id: id).remove() }
        historyFiles?.remove(server: id, userID: nil)
        historySettings.keptBytes = historySettings.keptBytes.filter { $0.key.server != id }
        reminders.removeAll(server: id)
        drafts.removeAll(server: id)
        hiddenDescriptions.removeAll(server: id)
        roomEdits.removeAll(server: id)
        addedRooms.removeAll(server: id)
        proposals.removeAll(server: id)
        roomArrangement.removeAll(server: id)
        seenReactions.removeAll(server: id)
        positions.remove(server: id)
    }

    /// Whether the device has a network, as the app's path monitor last said.
    public private(set) var networkAvailable = true

    public func networkChanged(available: Bool) {
        networkAvailable = available
        for session in sessions.values { session.networkChanged(available: available) }
    }

    @discardableResult
    private func startSession(for record: ServerRecord) -> ServerSession {
        let keeping = historyFiles.map { HistoryKeeping(files: $0, settings: historySettings) }
        let session = ServerSession(record: record, tokens: tokens, positions: positions, mediaSettings: mediaSettings, addedRooms: addedRooms,
                                    roomArrangement: roomArrangement, seenReactions: seenReactions,
                                    keeping: keeping, proposals: proposals, linkPreviews: linkPreviews, receiptSettings: receiptSettings,
                                    outboxFile: serverStore.map { OutboxFile(directory: $0.directory, id: record.id) }, environment: environment)
        session.onRecordChange = { [weak self] changed in self?.accountChanged(changed) }
        session.onInput = { [weak self] in self?.attention.input() }
        if attention.idle { session.setIdle(true, inputAt: attention.inputAt) }
        session.networkChanged(available: networkAvailable)
        sessions[record.id] = session
        session.start()
        return session
    }

    private func accountChanged(_ record: ServerRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index].account = record.account
        records[index].passkeyPageSince = record.passkeyPageSince
        save()
    }

    private func save() {
        guard let serverStore else { return }
        do {
            try serverStore.save(records)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}
