import ApronKit
import AVFoundation
import SwiftUI
import UIKit

/// The design-review renderer. With `LADLE_SHOTS_DIR` set, it seeds `PreviewFixtures`, renders
/// the first run (no servers) and each screen the web-parity pairs compare at iPhone size
/// (390x844) in dark and light, the timeline at AX3, and the iPad split view (1180x820) in dark
/// and light, writes a PNG per shot and `contrast.json`, and quits. AGENTS.md, "Design review", has the commands.
@main
struct ShotsApp: App {
    @State private var shot = AnyView(Color.clear)

    var body: some Scene {
        WindowGroup {
            shot.task { await Renderer.run { shot = $0 } }
        }
    }
}

enum Screen: String, CaseIterable {
    case firstRun = "first-run", servers, connect, connectScanned = "connect-scanned", rooms, timeline, mention, members, reaction, attachments, media, links, viewer, ipad
    case roomsFresh = "rooms-fresh", threadsSheet = "threads-sheet", threadsSheetThread = "threads-sheet-thread"
    case textLimit = "text-limit", guestComposer = "guest-composer", guestHistoryEnd = "guest-history-end", timelineGap = "timeline-gap"
    case emoji, emojiPicker = "emoji-picker", emojiShortcode = "emoji-shortcode", commands
    case commandForms = "command-forms", commandCard = "command-card", commandReference = "command-reference"
    case linkCards = "link-cards", composerLinkPreviews = "composer-link-previews", sentLinkPreview = "sent-link-preview", roomMention = "room-mention", selectText = "select-text"
    case reminder, reminderCustom = "reminder-custom"
    case markdown, documentMarkdown = "document-markdown", documentText = "document-text", mediaGate = "media-gate", mediaGateLoaded = "media-gate-loaded", mediaGateBlocked = "media-gate-blocked"
    case you, profileCard = "profile-card", profileCardOffline = "profile-card-offline", serverPane = "server-pane", serverPaneDemo = "server-pane-demo", mentionChip = "mention-chip"
    case draftKept = "draft-kept", typing, ipadTyping = "ipad-typing", rolePicker = "role-picker", roleChip = "role-chip"
    case muted, paused, notificationsPaused = "notifications-paused", limited, outbox
    case serversTwoAccounts = "servers-two-accounts", ipadTwoAccounts = "ipad-two-accounts", accountChooser = "account-chooser", accountChooserSignIn = "account-chooser-signin"
    case appearance, appearanceCustom = "appearance-custom", preferences, preferencesMedia = "preferences-media", history
    case search, searchFiltered = "search-filtered", searchLoadMore = "search-load-more", roomsSearch = "rooms-search"
    case goTo = "go-to", goToScoped = "go-to-scoped", keyboardShortcuts = "keyboard-shortcuts", timelineKeyed = "timeline-keyed", ipadKeyed = "ipad-keyed"
    case roomsUnseenReactions = "rooms-unseen-reactions", unseenReactionJump = "unseen-reaction-jump"
    case select, selectLog = "select-log"
    case archiveAsk = "archive-ask", archiveRooms = "archive-rooms", archiveTimeline = "archive-timeline"
    case threadRenamed = "thread-renamed", startThread = "start-thread", roomsInactive = "rooms-inactive", editRoom = "edit-room", descriptionPutAway = "description-put-away", descriptionLong = "description-long", descriptionPreview = "description-preview"
    case directMessage = "direct-message", addedBanner = "added-banner", newPrivate = "new-private", newPrivateGroup = "new-private-group"
    case newRoomPrivate = "new-room-private", privateFull = "private-full", roomsPrivate = "rooms-private"
    case addMembers = "add-members", membersPrivate = "members-private"
    case signInQRNotice = "signin-qr-notice", signInQRWarning = "signin-qr-warning", signInQRCode = "signin-qr-code"
    case membersFolded = "members-folded", membersTruncated = "members-truncated", profileCardTruncated = "profile-card-truncated"
    case reconnectPill = "reconnect-pill", checkingPill = "checking-pill", catchingUpLine = "catching-up-line", olderPill = "older-pill"
    case roomsReconnecting = "rooms-reconnecting", ipadCatchingUp = "ipad-catching-up"
    case commandFailed = "command-failed"
    case offline, offlineRooms = "offline-rooms", offlineUnavailable = "offline-unavailable", backOnline = "back-online"
    case emojiStandard = "emoji-standard"
    case floatingDay = "floating-day", mentionPulse = "mention-pulse", mentionRun = "mention-run", welcome
    case connectPasskey = "connect-passkey", connectPasskeyCreate = "connect-passkey-create", connectPasskeyUnavailable = "connect-passkey-unavailable", connectPasskeyOffer = "connect-passkey-offer"
    case connectExternal = "connect-external", youSignIn = "you-signin", youAddEmail = "you-add-email", roomsHeld = "rooms-held", roomsNudge = "rooms-nudge"
    case liveTextFinished = "live-text-finished", liveText = "live-text", liveTextWaiting = "live-text-waiting", terminalViewer = "terminal-viewer"
    case readReceipts = "read-receipts", profileReceipts = "profile-receipts"
    case roomsNewerServer = "rooms-newer-server", serverPaneNewer = "server-pane-newer"
    case roomsStarting = "rooms-starting", roomStarting = "room-starting", timelineFirstPage = "timeline-first-page", roleOverflow = "role-overflow"
    // Last of the phone shots: Browse Rooms lists the garden and the book club into home's store,
    // which the `#` list would then offer.
    case roomsOrdered = "rooms-ordered", roomsFolded = "rooms-folded", roomsThreadsFolded = "rooms-threads-folded", roomsReorder = "rooms-reorder"
    case browseRooms = "browse-rooms", roomPeek = "room-peek", roomsReading = "rooms-reading"
    case threadPeek = "thread-peek", roomsReadingThread = "rooms-reading-thread", threadsSheetReading = "threads-sheet-reading"

    /// Shots of the garden read before joining, with its threads listed under it (#198).
    var readsGarden: Bool { [.roomsReading, .threadPeek, .roomsReadingThread, .threadsSheetReading].contains(self) }

    /// The rooms list in an order of the user's own, rather than as first listed.
    var isReordered: Bool { self == .roomsOrdered || self == .roomsReorder }
    case editEmbeds = "edit-embeds", stagedRename = "staged-rename", voiceNote = "voice-note"
    case composerGrown = "composer-grown", composerFull = "composer-full", composerPreview = "composer-preview"
    // Last declared: `/live` posts into the Load test thread, which the live text shots show.
    case liveTyping = "live-typing"

    /// Shots of home with its notifications paused.
    var isPaused: Bool { self == .paused || self == .notificationsPaused }

    /// Shots with sites blocked and trusted in Preferences > Media.
    var hasSiteLists: Bool { self == .mediaGateBlocked || self == .preferencesMedia }

    var isPad: Bool { self == .ipad || self == .ipadTyping || self == .ipadCatchingUp || self == .ipadTwoAccounts || self == .ipadKeyed }

    /// What the reconnect shots hold the timeline at.
    var heldLoading: PaneLoading.Shown? {
        switch self {
        case .reconnectPill: PaneLoading.Shown(pill: "Reconnecting…")
        case .checkingPill: PaneLoading.Shown(pill: "Checking for new messages…")
        case .catchingUpLine, .ipadCatchingUp: PaneLoading.Shown(catchingUpLine: true)
        case .olderPill: PaneLoading.Shown(older: "Loading earlier messages…")
        case .offline: PaneLoading.Shown(readingLocally: true, offline: true)
        case .offlineUnavailable: PaneLoading.Shown(readingLocally: true)
        case .backOnline: PaneLoading.Shown(backOnline: "Back online · 2 new messages · 4 sent")
        default: nil
        }
    }
}

@MainActor
enum Renderer {
    static let phone = CGSize(width: 390, height: 844)
    static let pad = CGSize(width: 1180, height: 820)

    static func run(show: (AnyView) -> Void) async {
        guard let path = ProcessInfo.processInfo.environment["LADLE_SHOTS_DIR"],
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        else { return }
        let directory = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        scene.titlebar?.titleVisibility = .hidden
        scene.titlebar?.toolbar = nil
        Appearance.apply()
        let media = URLSessionConfiguration.default
        media.protocolClasses = [FixtureMedia.self] + (media.protocolClasses ?? [])
        MediaLoader.shared = MediaLoader(configuration: media)
        LinkPreviews.shared = LinkPreviews(directory: nil) { url in
            url.host() == "git.example" ? FixtureMedia.wikiPreview : nil
        }
        let staged = FixtureMedia.stagedAttachments()
        UserDefaults.standard.set(true, forKey: "otherThreadsOpen")

        let store = await PreviewFixtures.makeStore()
        guard let home = store.session(for: PreviewFixtures.homeID) else { exit(1) }
        signIn = await PreviewFixtures.makeSignInStore()
        hole = await PreviewFixtures.makeHoleStore()
        mentionRun = await PreviewFixtures.makeMentionRunStore()
        newer = await PreviewFixtures.makeNewerServerStore()
        starting = PreviewFixtures.makeStartingStore()
        reactionNews = await PreviewFixtures.makeStore(reactionNews: true)
        twoAccounts = await PreviewFixtures.makeTwoAccountsStore()
        offline = await PreviewFixtures.makeOfflineStore()
        let firstListed = home.roomTree.map(\.roomID)

        var shots: [(screen: Screen, style: UIUserInterfaceStyle, large: Bool, look: Look?)] = []
        for screen in Screen.allCases where screen != .limited && screen != .privateFull && screen != .outbox {
            shots.append((screen, .dark, false, Look.seeded(screen)))
            shots.append((screen, .light, false, Look.seeded(screen)))
        }
        shots.append((.timeline, .dark, true, nil))
        shots.append((.liveTyping, .dark, true, nil))
        shots.append((.guestHistoryEnd, .dark, true, nil))
        shots.append((.unseenReactionJump, .dark, true, nil))
        shots.append((.serversTwoAccounts, .dark, true, nil))
        shots.append((.timelineGap, .dark, true, nil))
        // The busy room in each premade theme but Apron, which every other shot is in, and in the
        // custom CSS of the custom Appearance shot.
        for look in PremadeTheme.all.dropFirst().map(Look.premade) + [Look.custom] {
            shots.append((.timeline, .dark, false, look))
            shots.append((.timeline, .light, false, look))
        }
        // Highlighted code, inline code in a code face that is not SF Mono, and emphasis in the
        // faces with no italic cut (Recursive, Nunito, SF Rounded), drawn oblique.
        for look in PremadeTheme.all.filter({ $0.id == "ferrous" || $0.id == "gumball" }).map(Look.premade) + [Look.custom] {
            shots.append((.markdown, .dark, false, look))
            shots.append((.markdown, .light, false, look))
        }
        // The busy room drawn in Apron and then given Linocut without being made again: what a
        // theme chosen in Preferences does to the screens already open.
        shots.append((.timeline, .dark, false, Look.switched))
        // Late, since the message its server never answers leaves home's outbox busy.
        shots.append((.outbox, .dark, false, nil))
        shots.append((.outbox, .light, false, nil))
        // After the others, since it starts home's fifth private room, which the rooms list would show.
        shots.append((.privateFull, .dark, false, nil))
        shots.append((.privateFull, .light, false, nil))
        // Last, since the waits it asks for hold home back for the shots after it.
        shots.append((.limited, .dark, false, nil))
        shots.append((.limited, .light, false, nil))

        let only = ProcessInfo.processInfo.environment["LADLE_SHOTS_ONLY"]
        for shot in shots {
            let theme = shot.look?.label.map { "-\($0)" } ?? ""
            let name = "ladle-\(shot.screen.rawValue)\(theme)-\(shot.large ? "ax3" : shot.style == .dark ? "dark" : "light").png"
            if let only, !name.contains(only) { continue }
            let size = shot.screen.isPad ? pad : phone
            scene.sizeRestrictions?.minimumSize = .zero
            scene.sizeRestrictions?.maximumSize = size
            scene.sizeRestrictions?.minimumSize = size
            scene.windows.first?.overrideUserInterfaceStyle = shot.style
            store.appearance.update(shot.look?.preferences ?? .default)
            ActiveTheme.shared.theme = shot.look?.drawnIn ?? store.appearance.shown
            await seedReminder(shot.screen == .reminder, in: store, home: home)
            await seedPause(shot.screen.isPaused, home: home)
            seedSites(shot.screen.hasSiteLists, in: store)
            UserDefaults.standard.set(shot.screen == .roomsInactive, forKey: "inactiveThreadsOpen")
            UserDefaults.standard.set(shot.screen == .roomsFolded || shot.screen.readsGarden, forKey: "roomsSectionFolded")
            UserDefaults.standard.set(shot.screen == .roomsFolded || shot.screen.readsGarden, forKey: "privateSectionFolded")
            seedOrder(shot.screen.isReordered, in: store, home: home, firstListed: firstListed)
            home.foldThreads("general", shot.screen == .roomsThreadsFolded)
            UserDefaults.standard.set(true, forKey: "memberOnlineOpen")
            UserDefaults.standard.set(shot.screen != .membersFolded, forKey: "memberOfflineOpen")
            if shot.screen == .limited { await seedWaits(home: home) }
            if shot.screen == .commandFailed { await seedCommandFailure(home: home) }
            await seedOutbox(shot.screen == .outbox, home: home, staged: staged)
            if shot.screen.readsGarden {
                _ = try? await home.listUnjoinedRooms()
                try? await home.open(PreviewFixtures.gardenRoomID)
            }
            if shot.screen == .privateFull, !home.atPrivateRoomLimit { _ = try? await home.startPrivateRoom(with: []) }
            show(AnyView(view(shot.screen, store: store, home: home, staged: staged)
                .environment(\.fixedTypeSize, shot.large ? .accessibility3 : .large)
                .environment(\.scenePhase, .inactive)
                .environment(\.liveSessions, SessionLookup(store.liveSessions(for:)))
                .environment(\.fixedNow, PreviewFixtures.now)
                .dynamicTypeSize(shot.large ? .accessibility3 : .large)
                .apronStyle()
                .id(UUID())))
            if shot.screen == .liveTyping {
                // Once the last shot's view is gone: leaving the room it typed live in finished it.
                try? await Task.sleep(for: .milliseconds(300))
                await seedLiveTyping(home: home)
            }
            try? await Task.sleep(for: .milliseconds(shot.screen.isPad ? 2500 : 1500))
            if shot.look?.drawnIn != nil {
                ActiveTheme.shared.theme = store.appearance.shown
                try? await Task.sleep(for: .milliseconds(1000))
            }
            capture(scene, to: directory.appending(path: name))
        }
        writeContrast(to: directory.appending(path: "contrast.json"))
        exit(0)
    }

    /// The sign-in shots' own world (`PreviewFixtures.makeSignInStore`).
    static var signIn = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// A server on a newer protocol version (`PreviewFixtures.makeNewerServerStore`).
    static var newer = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// A server that never answers (`PreviewFixtures.makeStartingStore`).
    static var starting = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// The changelog opened at an old message, with the gap row between its window and the newest page.
    static var hole = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    static var mentionRun = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// New reactions to Sam's messages in #general (`PreviewFixtures.newReactions`).
    static var reactionNews = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// Home as Sam and as the Sous Chef bot (`PreviewFixtures.makeTwoAccountsStore`).
    static var twoAccounts = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())
    /// Home with no network and what you did since waiting (`makeOfflineStore`).
    static var offline = SessionStore(serverStore: nil, tokens: InMemoryTokenStore())

    static func view(_ screen: Screen, store: SessionStore, home: ServerSession, staged: [StagedFile]) -> AnyView {
        let owner = signIn.session(for: PreviewFixtures.ownerID)
        let fresh = signIn.session(for: PreviewFixtures.freshID)
        return switch screen {
        case .connectPasskey, .connectPasskeyCreate:
            AnyView(ConnectView(store: signIn, record: fresh?.record, startMethod: .passkey,
                                startPasskeyMode: screen == .connectPasskeyCreate ? .register : .login))
        case .connectPasskeyUnavailable:
            AnyView(ConnectView(store: store, record: store.session(for: PreviewFixtures.demoID)?.record, startMethod: .passkey))
        case .connectPasskeyOffer:
            AnyView(ConnectView(store: signIn, record: fresh?.record, startMethod: .passkey, startPasskeyOffer: PreviewFixtures.passkeyOffer))
        case .connectExternal:
            AnyView(ConnectView(store: signIn, record: fresh?.record, startMethod: .external))
        case .youSignIn:
            AnyView(owner.map { YouView(session: $0) })
        case .youAddEmail:
            AnyView(owner.map { YouView(session: $0, adding: AddSignInRows.Adding(email: "sam@example.com", codeSent: true)) })
        case .roomsHeld:
            AnyView(signIn.session(for: PreviewFixtures.heldID).map { held in NavigationStack { RoomListView(session: held, open: { _ in }) } })
        case .roomsNudge:
            AnyView(owner.map { owner in NavigationStack { RoomListView(session: owner, open: { _ in }) } })
        case .roomsNewerServer:
            AnyView(newer.session(for: PreviewFixtures.newerID).map { next in NavigationStack { RoomListView(session: next, open: { _ in }) } })
        case .roomsStarting:
            // A first visit still connecting: placeholder rooms, not an empty list.
            AnyView(starting.session(for: PreviewFixtures.startingID).map { slow in NavigationStack { RoomListView(session: slow, open: { _ in }) } })
        case .roomStarting:
            // The iPad detail while that first visit connects: placeholder messages and "Connecting…".
            AnyView(starting.session(for: PreviewFixtures.startingID).map { slow in RoomLoading(label: slow.startingWords).background(Palette.timeline) })
        case .roleOverflow:
            // Four roles beside a name in narrower and narrower rows: those that don't fit stack behind the last shown, "+N".
            AnyView(VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                ForEach([360, 240, 170, 120], id: \.self) { width in
                    HStack(spacing: Tokens.Space.s2) {
                        Text("Dev").apText(.body, .semibold).foregroundStyle(Palette.ink).layoutPriority(1)
                        RoleBadges(roles: ["bot", "deploy", "nightly", "release"])
                        Spacer(minLength: 0)
                    }
                    .frame(width: CGFloat(width), alignment: .leading)
                    .overlay(alignment: .trailing) { Rectangle().fill(Palette.line).frame(width: 1) }
                }
                Spacer()
            }
            .padding(Tokens.Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.timeline))
        case .timelineFirstPage:
            // A room whose first page has not come: placeholder rows and "Loading messages…".
            AnyView(starting.session(for: PreviewFixtures.startingID).map { slow in
                NavigationStack { TimelineView(session: slow, roomID: "general", reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
            })
        case .serverPaneNewer:
            AnyView(newer.session(for: PreviewFixtures.newerID).map { ServerPaneView(session: $0) })
        case .roomsUnseenReactions:
            // #general's row with its unread count and, beside it, the new reactions to your messages.
            AnyView(PhoneShot(store: reactionNews, server: PreviewFixtures.homeID, returningFrom: PreviewFixtures.busyRoomID))
        case .unseenReactionJump:
            // The busy room with "3 new reactions" over the timeline, the way to the oldest.
            AnyView(reactionNews.session(for: PreviewFixtures.homeID).map { session in
                NavigationStack {
                    TimelineView(session: session, roomID: PreviewFixtures.busyRoomID, reminders: reactionNews.reminders,
                                 hidden: reactionNews.hiddenDescriptions, roomEdits: reactionNews.roomEdits, drafts: Drafts())
                }
            })
        default:
            screens(screen, store: store, home: home, staged: staged)
        }
    }

    static func screens(_ screen: Screen, store: SessionStore, home: ServerSession, staged: [StagedFile]) -> AnyView {
        switch screen {
        case .appearance:
            AnyView(NavigationStack { AppearanceView(editor: ThemeEditor(settings: store.appearance)) })
        case .appearanceCustom:
            AnyView(NavigationStack { ThemeCSSView(editor: ThemeEditor(settings: store.appearance)) })
        case .firstRun:
            AnyView(NavigationStack {
                ServerListView(store: SessionStore(serverStore: nil, tokens: InMemoryTokenStore()), open: { _ in }, connecting: .constant(nil))
            })
        case .servers:
            AnyView(NavigationStack { ServerListView(store: store, open: { _ in }, connecting: .constant(nil)) })
        case .connect:
            AnyView(ConnectView(store: store, canScan: true))
        case .connectScanned:
            AnyView(ConnectView(store: store, prefill: TokenPayload(token: "inv_Qm7x", server: URL(string: "wss://chat.example/ws")),
                                canScan: true))
        case .rooms:
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.busyRoomID))
        case .roomsFresh:
            // Before any room is opened: under each room only its joined threads with news.
            AnyView(PhoneShot(store: store, server: home.record.id))
        case .threadsSheet, .threadsSheetThread:
            // The room header's Threads: #general's, from the room and from Release 0.2.
            AnyView(ThreadsSheet(session: home, roomID: screen == .threadsSheet ? PreviewFixtures.busyRoomID : PreviewFixtures.releaseThreadID,
                                 open: { _ in }, newThread: {}))
        case .timeline:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .mention:
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "Thanks @"))))
            })
        case .members:
            AnyView(NavigationStack { MemberList(session: home, roomID: PreviewFixtures.busyRoomID) })
        case .reaction:
            // Named for the message it reacts to, the busy room's last.
            AnyView(ReactionPicker(session: home, caption: home.timeline(PreviewFixtures.busyRoomID).last.map(home.reactCaption(for:))) { _ in })
        case .attachments:
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.mediaRoomID, ComposerDraft(field: DraftField(text: "Both sides of mine"), files: staged)))
            })
        case .composerGrown, .composerFull, .composerPreview:
            // A draft past one line: the buttons in a row under the field, with Expand (#245); then
            // the full panel in Write and in Preview (#229, #243), as tall as the Mac's pane allows.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.mediaRoomID, ComposerDraft(field: DraftField(text: screen == .composerGrown
                                 ? "Kettle's on.\nWho wants tea?"
                                 : "Plan for **Friday**:\n\n- [ ] Ship the *glaze*\n- [ ] Ask Ada about `ladle-icons`\n- [x] Order pans\n\n> Keep it short."))))
            }
            .environment(\.shotPins, ShotPins(composer: screen == .composerFull ? .write : screen == .composerPreview ? .preview : nil)))
        case .voiceNote:
            // A recorded voice note on the draft, its waveform drawn at once (#235, #237, #241).
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.mediaRoomID, ComposerDraft(files: [FixtureMedia.voiceNote()])))
            })
        case .stagedRename:
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.mediaRoomID, ComposerDraft(field: DraftField(text: "Both sides of mine"), files: staged.suffix(2) + staged.prefix(2))))
            }
            .environment(\.shotPins, ShotPins(renaming: "receipt-flea-market.pdf")))
        case .descriptionPreview:
            // A description five and a half lines cut, folded and opened, and a short one: Read all only on the cut one.
            AnyView(DescriptionPreviewShot(session: home))
        case .editEmbeds:
            // Sam's two photos, a reply, being edited: the first renamed.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts(),
                             editing: editedUploads(home))
            }
            .environment(\.shotPins, ShotPins(scrollTo: PreviewFixtures.editedUploadsID.text)))
        case .media:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.mediaRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .links:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .viewer:
            AnyView(MediaViewer(items: home.mediaItems(in: PreviewFixtures.mediaRoomID),
                                selection: home.mediaItems(in: PreviewFixtures.mediaRoomID).first { $0.name == "dansk-pot.jpg" }?.id ?? ""))
        case .textLimit:
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: String(repeating: "Release notes for 0.2, every change since August. ", count: 82) + "🎉"))))
            })
        case .guestComposer:
            AnyView(NavigationStack {
                if let demo = store.session(for: PreviewFixtures.demoID) { TimelineView(session: demo, roomID: "lobby", reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
            })
        case .timelineGap:
            // The changelog opened by a link to its sixth message: the window from it, then the
            // gap row, then the newest page. The link is the shot's `place`; the gap row is scrolled
            // to the middle and waits for a tap, so the render shows it and not the page it loads.
            AnyView(NavigationStack {
                if let changelog = hole.session(for: PreviewFixtures.holeID) {
                    TimelineView(session: changelog, roomID: PreviewFixtures.holeRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                                 drafts: Drafts(), place: .constant(PreviewFixtures.holeLink))
                }
            }
            .environment(\.shotPins, ShotPins(scrollTo: TimelineItem.gapID(PreviewFixtures.holeGap), scrollAnchor: .center, gapWaits: true)))
        case .guestHistoryEnd:
            // The demo's news, paged back until the server asks the guest to sign in.
            AnyView(NavigationStack {
                if let demo = store.session(for: PreviewFixtures.demoID) {
                    TimelineView(session: demo, roomID: PreviewFixtures.guestHistoryRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts())
                }
            }
            .environment(\.shotPins, ShotPins(scrollTo: OlderHistoryPrompt.rowID)))
        case .emoji:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.emojiRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .emojiPicker:
            AnyView(ReactionPicker(session: home, caption: home.timeline(PreviewFixtures.busyRoomID).last.map(home.reactCaption(for:))) { _ in })
        case .emojiShortcode:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.emojiRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.emojiRoomID, ComposerDraft(field: DraftField(text: "Lunch :pa")))) })
        case .commands:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "/inv")))) })
        case .commandForms:
            // `ext:command_list`'s forms: `/emoji ` lists `emoji add` and `emoji remove`.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "/emoji ")))) })
        case .commandCard:
            // A command named whole, its arguments being typed: the card above the composer.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "/invite-device add")))) })
        case .commandReference:
            AnyView(CommandReferenceSheet(session: home, roomID: PreviewFixtures.busyRoomID) { _ in })
        case .liveTextFinished:
            // Scrolled to the finished terminal, above the live ones.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.liveTextRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(scrollTo: PreviewFixtures.finishedTerminalMessageID)))
        case .liveText:
            // Scrolled to the live terminal, above the two waiting for their writer.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.liveTextRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(scrollTo: PreviewFixtures.liveTerminalMessageID)))
        case .liveTyping:
            // `/live` in the Load test thread: the composer's draft is the newest message, as it is typed.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.liveTextRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: liveDrafts) })
        case .liveTextWaiting:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.liveTextRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .terminalViewer:
            AnyView(Group {
                if let embed = home.store.message(LogID(PreviewFixtures.liveTerminalMessageID)!)?.embedList.first {
                    TerminalViewer(title: embed.title ?? "Terminal", embed: embed, session: home)
                }
            })
        case .readReceipts:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.groupRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .profileReceipts:
            AnyView(PreferencesView(store: store, request: PreferencesRequest(section: .profile, server: PreviewFixtures.homeID)))
        case .linkCards:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkCardRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .composerLinkPreviews:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkCardRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.linkCardRoomID, ComposerDraft(field: DraftField(text: PreviewFixtures.linkPreviewDraft)))) })
        case .sentLinkPreview:
            // Eun-ji's message with the GitHub card her composer built, as others see it.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkCardRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(scrollTo: PreviewFixtures.sentLinkPreviewID)))
        case .roomMention:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkCardRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.linkCardRoomID, ComposerDraft(field: DraftField(text: "Moving this to #s")))) })
        case .selectText:
            AnyView(SelectTextSheet(text: home.timeline(PreviewFixtures.busyRoomID).first { $0.plainText.hasPrefix("Notes from the sync") }
                .map { MessageText.plain($0.body) } ?? "") {})
        case .reminder:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .reminderCustom:
            AnyView(ReminderDateSheet(date: .constant(Date(timeIntervalSince1970: 1_793_440_800)), set: {}, cancel: {}))
        case .markdown:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.markdownRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .documentMarkdown:
            AnyView(DocumentViewer(name: "RELEASE.md", file: shotFile("RELEASE.md", """
            # Release 0.2

            Shipping **Friday**. Ask @Sam in #general, or see [the wiki](https://home.example/wiki).

            ## Checklist
            1. Version bump
            2. Origin check

            > The backoff starts over when the app returns.
            """), kind: .markdown))
        case .documentText:
            AnyView(DocumentViewer(name: "aprond.txt", file: shotFile("aprond.txt", """
            2026-12-17T09:10:00Z INFO listening on 127.0.0.1:8080, origins https://home.example https://web.apron.chat
            2026-12-17T09:10:02Z INFO ada signed in with a passkey from https://home.example
            2026-12-17T09:11:40Z WARN typing updates limited to 10 per minute for guest_7
            """), kind: .text))
        case .mediaGate:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.elsewhereRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .mediaGateLoaded:
            // Load, tapped on both images and the video.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.elsewhereRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .onAppear {
                    for url in [PreviewFixtures.externalImageURL, PreviewFixtures.unreachableImageURL, "https://video.example/glyph.mp4"] {
                        home.mediaSettings.loadOnce(URL(string: url)!)
                    }
                })
        case .you:
            AnyView(YouView(session: home))
        case .profileCard:
            AnyView(ProfileCardView(session: home, request: ProfileRequest(user: UserObject(["user_id": "ada"])!, roomID: "ops")))
        case .profileCardOffline:
            AnyView(ProfileCardView(session: home, request: ProfileRequest(user: UserObject(["user_id": "dev"])!, roomID: PreviewFixtures.busyRoomID)))
        case .mentionChip:
            // Eun-ji's "@Sam", revealed and highlighted as a link to it opens it.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts(),
                             place: .constant(ApronLink(room: PreviewFixtures.busyRoomID, message: LogID("1793092500000"))))
            })
        case .serverPane:
            AnyView(ServerPaneView(session: home))
        case .serverPaneDemo:
            AnyView(Group { if let demo = store.session(for: PreviewFixtures.demoID) { ServerPaneView(session: demo) } })
        case .draftKept:
            // The busy room's kept draft as a relaunch brings it back: a reply to Eun-ji, text and a photo.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(
                                 field: DraftField(mode: .reply(LogID("1793092500000")!), text: "On it. Here's the 20 pt one at 3x"),
                                 files: Array(staged.prefix(1)))))
            })
        case .threadRenamed:
            // The Release thread's rename, and in #general (the busy room) Dev's join.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.releaseThreadID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .editRoom:
            AnyView(RoomFormSheet(kind: .room, mode: .edit, title: home.editableTitle(of: PreviewFixtures.emojiRoomID),
                                  description: home.roomDescription(PreviewFixtures.emojiRoomID) ?? "") { _, _ in })
        case .descriptionPutAway:
            // The kitchen's pinned description put away with its ×: its first line under the title.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.emojiRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts())
            }
            .onAppear {
                store.hiddenDescriptions.hide(DraftKey(server: home.record.id, roomID: PreviewFixtures.emojiRoomID),
                                              description: home.roomDescription(PreviewFixtures.emojiRoomID) ?? "")
            })
        case .descriptionLong:
            // A description past five and a half lines, cut there and faded (#246), over the kitchen.
            AnyView(VStack {
                PinnedDescription(text: """
                    Pots, pans and :apron:. What lives where:

                    - **Pans** on the left rail, heaviest low
                    - Knives in the block, never the drawer
                    - The good whisk is *not* for eggs

                    Wash up before you leave. The rota is in #garden, and Ada keeps the spare keys.
                    """, thread: false, session: home, open: .constant(false), dismiss: {})
                Spacer()
            }
            .padding(Tokens.Space.s4)
            .background(Palette.timeline))
        case .roomsInactive:
            // Inactive unfolded, back from the untitled thread there.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.untitledThreadID))
        case .startThread:
            // Start Thread on Bram's checklist message: its first line as the title, its text quoted.
            AnyView(Group {
                if let message = home.timeline(PreviewFixtures.busyRoomID).first(where: { $0.plainText.hasPrefix("Did anyone look") }) {
                    RoomFormSheet(kind: .thread, mode: .create, subtitle: "In general", title: ThreadStart.title(message.body),
                                  description: ThreadStart.description(message.body) ?? "") { _, _ in }
                }
            })
        case .addMembers:
            // Adding to ops: Ada picked, and "@carol" typed, whom the session doesn't know.
            AnyView(AddMembersSheet(session: home, roomID: "ops", picker: {
                var picker = PeoplePicker()
                picker.toggle("ada")
                picker.query = "@carol"
                return picker
            }()))
        case .membersPrivate:
            // Launch plan's members, with the + that adds people.
            AnyView(NavigationStack { MemberList(session: home, roomID: PreviewFixtures.addedRoomID) })
        case .membersFolded:
            // #general's members with Offline folded away.
            AnyView(NavigationStack { MemberList(session: home, roomID: PreviewFixtures.busyRoomID) })
        case .membersTruncated:
            // The demo's lobby, listed only by its most recently active.
            AnyView(Group { if let demo = store.session(for: PreviewFixtures.demoID) { NavigationStack { MemberList(session: demo, roomID: "lobby") } } })
        case .profileCardTruncated:
            // Someone the lobby's truncated listing leaves out.
            AnyView(Group {
                if let demo = store.session(for: PreviewFixtures.demoID) {
                    ProfileCardView(session: demo, request: ProfileRequest(user: UserObject(["user_id": "mo", "name": "Mo"])!, roomID: "lobby"))
                }
            })
        case .roomsPrivate:
            // Back from the conversation with Ada: the Private section, each room with its faces.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.directRoomID))
        case .directMessage:
            // The conversation with Ada from its start: her face and line in the header, the intro card.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.directRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .addedBanner:
            // Ada added Sam to Launch plan: its banner under the header.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.addedRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .onAppear { store.addedRooms.add(DraftKey(server: home.record.id, roomID: PreviewFixtures.addedRoomID)) })
        case .newPrivate:
            // The + beside Private: Ada is already talked to; 4 of 5 private rooms.
            AnyView(NewPrivateSheet(session: home) { _, _ in })
        case .newPrivateGroup:
            // Bram and Eun-ji picked: their chips, and Name for the group.
            AnyView(NewPrivateSheet(session: home, picker: {
                var picker = PeoplePicker()
                picker.toggle("bram")
                picker.toggle("eunji")
                return picker
            }()) { _, _ in })
        case .newRoomPrivate:
            AnyView(RoomFormSheet(kind: .room, mode: .create, privateChoice: .constant(true), title: "Launch", description: "") { _, _ in })
        case .privateFull:
            // At the server's limit, 5 of 5: your private rooms to leave, the quietest first.
            AnyView(NewPrivateSheet(session: home) { _, _ in })
        case .typing:
            // Ada and Bram typing: the header's subtitle on a phone.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.typingRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .rolePicker:
            // `@&` lists the roles others here hold, with how many each mentions.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "Release is out, @&"))))
            })
        case .limited:
            // Sending paused by a posting limit (the ring and Send counting down), and uploads
            // paused for two hours (the clock, which can be put away).
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: kept(home, PreviewFixtures.busyRoomID, ComposerDraft(field: DraftField(text: "Right after this"))))
            })
        case .muted:
            // A muted room: the bell-off left of ⋯ in its header, and its thread card.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.mutedRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .paused:
            // The profile bar while paused, over the muted room and its thread's bells.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.busyRoomID))
        case .notificationsPaused:
            AnyView(PreferencesView(store: store, request: PreferencesRequest(section: .profile, server: PreviewFixtures.homeID)))
        case .preferences:
            AnyView(PreferencesView(store: store))
        case .preferencesMedia:
            AnyView(PreferencesView(store: store, request: PreferencesRequest(section: .media)))
        case .mediaGateBlocked:
            // The remote room with evildomain.example.com blocked after Load in the shot before: its image gives way to its address.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.elsewhereRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .history:
            AnyView(PreferencesView(store: store, request: PreferencesRequest(section: .history)))
        case .search:
            // Every room's messages with "icon", newest first, the word marked.
            AnyView(SearchView(session: home, initial: "icon", focusesField: false))
        case .searchFiltered:
            // Started narrowed to the design room, as from its header, with "room:" suggesting rooms at the caret.
            AnyView(SearchView(session: home, initial: ServerSession.searchStart(in: PreviewFixtures.linkRoomID) + "icon room:", focusesField: false))
        case .searchLoadMore:
            // The changelog's "green" with older history still on the server, below the window
            // and in the hole above it: Load More from Server (apron-web #220) under the results.
            AnyView(Group {
                if let changelog = hole.session(for: PreviewFixtures.holeID) {
                    SearchView(session: changelog, initial: "room:#changelog green", focusesField: false)
                }
            })
        case .goTo, .goToScoped:
            // Search's rooms and threads (⌘K) for "de", joined first; then #general's threads for "hi", with the line on those not joined the server listed.
            AnyView(FindSheet(session: home, roomID: PreviewFixtures.busyRoomID, mode: .rooms, open: { _ in },
                              startingText: screen == .goTo ? "de" : "room:#\(PreviewFixtures.busyRoomID) hi", focusesField: false))
        case .keyboardShortcuts:
            AnyView(KeyboardShortcutsSheet())
        case .timelineKeyed:
            // The keyboard on the busy room's newest message (#219): its soft fill and ink bar.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(scrollTo: newestStop(home, PreviewFixtures.busyRoomID), keyed: newestStop(home, PreviewFixtures.busyRoomID))))
        case .ipadKeyed:
            AnyView(SplitLayout(store: store, serverID: .constant(PreviewFixtures.homeID.uuidString),
                                roomID: .constant(PreviewFixtures.busyRoomID), place: .constant(nil), connecting: .constant(nil))
                .environment(\.shotPins, ShotPins(scrollTo: newestStop(home, PreviewFixtures.busyRoomID), keyed: newestStop(home, PreviewFixtures.busyRoomID))))
        case .select:
            // The busy room's last three messages picked, the bar in the composer's place.
            AnyView(NavigationStack {
                TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits,
                             drafts: Drafts(), picking: lastThree(home))
            })
        case .selectLog:
            // What Copy puts on the pasteboard for them: the Markdown log, shown as text.
            AnyView(SelectTextSheet(text: home.markdownLog(of: lastThree(home)?.ids ?? [], in: PreviewFixtures.busyRoomID, now: PreviewFixtures.now)) {})
        case .archiveAsk:
            // Home exported, then opened: first, whether its images may load from the site it names.
            AnyView(ArchiveViewer(opened: OpenedExport(archive: exported(home, media: true)), mediaSettings: store.mediaSettings))
        case .archiveRooms:
            AnyView(ArchiveViewer(opened: OpenedExport(archive: exported(home, media: false)), mediaSettings: store.mediaSettings))
        case .archiveTimeline:
            AnyView(ArchiveTimelineShot(archive: exported(home, media: false), roomID: PreviewFixtures.busyRoomID))
        case .roomsSearch:
            AnyView(NavigationStack { RoomListView(session: home, selected: nil, open: { _ in }, startingSearch: "des") })
        case .roleChip:
            // Ada's `@&announce` as a role chip, and the same words in code left as written.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.linkRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .signInQRNotice:
            // `/invite-device add phone`'s notice in ops, with Show QR Code under its link.
            AnyView(NavigationStack { TimelineView(session: home, roomID: "ops", reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .signInQRWarning:
            AnyView(SignInQRSheet(link: URL(string: PreviewFixtures.inviteDeviceLink)!) {})
        case .signInQRCode:
            AnyView(SignInQRSheet(link: URL(string: PreviewFixtures.inviteDeviceLink)!, revealed: true) {})
        case .emojiStandard:
            // `:smi`: the kitchen's custom :smilingpan: first, then the standard emoji, the first row highlighted.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.emojiRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: kept(home, PreviewFixtures.emojiRoomID, ComposerDraft(field: DraftField(text: "Lunch :smi")))) })
        case .commandFailed:
            // `/kick @dev` in ops, which the server refused: its reason as a notice, and the draft given back.
            AnyView(NavigationStack { TimelineView(session: home, roomID: "ops", reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: commandDrafts) })
        case .outbox:
            // Two of yours in the busy room: one the server refused (Not sent, Retry and Delete), and
            // one with a photo still sending, the photo its own tile, dimmed with "Sending…".
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(scrollTo: "bottom")))
        case .floatingDay:
            // Scrolled back to Eun-ji's mention: the day of the rows at the top floats there.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(floatingDay: true, scrollTo: "1793092500000")))
        case .mentionPulse:
            // Eun-ji's mention of Sam as it arrives, its ring a third of the way out.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.shotPins, ShotPins(pulse: 0.35, scrollTo: "1793092500000")))
        case .connectPasskey, .connectPasskeyCreate, .connectPasskeyUnavailable, .connectPasskeyOffer, .connectExternal, .youSignIn, .youAddEmail, .roomsHeld, .roomsNudge, .roomsNewerServer, .serverPaneNewer, .roomsStarting, .roomStarting, .timelineFirstPage, .roleOverflow, .roomsUnseenReactions, .unseenReactionJump:
            // Drawn by `view` from the sign-in store.
            AnyView(EmptyView())
        case .mentionRun:
            // Eun-ji's two mentions of Sam in a row as one highlight (#210), her thanks after, and
            // Bram's mention on its own.
            AnyView(NavigationStack {
                if let standup = mentionRun.session(for: PreviewFixtures.mentionRunID) {
                    TimelineView(session: standup, roomID: PreviewFixtures.mentionRunRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts())
                }
            })
        case .welcome:
            // The demo's welcome before `auth`, in its first room, help.
            AnyView(NavigationStack {
                if let demo = store.session(for: PreviewFixtures.demoID) { TimelineView(session: demo, roomID: "help", reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
            })
        case .ipad:
            AnyView(SplitLayout(store: store, serverID: .constant(PreviewFixtures.homeID.uuidString),
                                roomID: .constant(PreviewFixtures.busyRoomID), place: .constant(nil), connecting: .constant(nil)))
        case .serversTwoAccounts:
            // Home saved twice, as Sam and as the bot: each row carries its account's face.
            AnyView(NavigationStack { ServerListView(store: twoAccounts, open: { _ in }, connecting: .constant(nil)) })
        case .ipadTwoAccounts:
            // The rail with both of home's accounts, Sam's open.
            AnyView(SplitLayout(store: twoAccounts, serverID: .constant(PreviewFixtures.homeID.uuidString),
                                roomID: .constant(PreviewFixtures.busyRoomID), place: .constant(nil), connecting: .constant(nil)))
        case .accountChooser, .accountChooserSignIn:
            // A link to home, which both accounts could take: which one, and for a sign-in link a new account too.
            AnyView(AccountChooser(choice: AccountChoice(link: ApronLink(server: URL(string: "wss://home.example/ws")!, room: "general"),
                                                         token: screen == .accountChooserSignIn ? "inv_Qm7x" : nil, accounts: twoAccounts.records),
                                   store: twoAccounts, pick: { _ in }, newAccount: { _ in }))
        case .ipadTyping:
            // The same, wider: the line with the dots above the composer.
            AnyView(SplitLayout(store: store, serverID: .constant(PreviewFixtures.homeID.uuidString),
                                roomID: .constant(PreviewFixtures.typingRoomID), place: .constant(nil), connecting: .constant(nil)))
        case .reconnectPill, .checkingPill, .catchingUpLine, .olderPill:
            // The busy room through a reconnect's way back, as `PaneLoading` would show it.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.heldPaneLoading, screen.heldLoading))
        case .ipadCatchingUp:
            AnyView(SplitLayout(store: store, serverID: .constant(PreviewFixtures.homeID.uuidString),
                                roomID: .constant(PreviewFixtures.busyRoomID), place: .constant(nil), connecting: .constant(nil))
                .environment(\.heldPaneLoading, screen.heldLoading))
        case .roomsOrdered:
            // Moved by hand: random and kitchen to the top, the conversation with Ada last of Private.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.busyRoomID))
        case .roomsFolded:
            // Rooms and Private folded to their rooms with news, each with its …, markdown open.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.markdownRoomID))
        case .roomsThreadsFolded:
            // #general folded from its menu: its threads folded to the one with news, and its ….
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.busyRoomID))
        case .roomsReorder:
            AnyView(NavigationStack { RoomListView(session: home, selected: PreviewFixtures.busyRoomID, open: { _ in }, startsReordering: true) })
        case .browseRooms:
            AnyView(BrowseRoomsView(session: home, open: { _ in }))
        case .roomPeek:
            // The garden, open from Browse Rooms to read before joining, with Join in its header.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.gardenRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .roomsReading:
            // Back from the garden, read before joining: open under Other Rooms, Rooms and Private folded so it shows.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.gardenRoomID))
        case .threadPeek:
            // Seed swap, a thread of the garden, read without joining either, with Join in its header.
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.seedSwapThreadID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) })
        case .roomsReadingThread:
            // Back from Seed swap: the garden open under Other Rooms, all its threads under it, Seed swap highlighted.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.seedSwapThreadID))
        case .threadsSheetReading:
            // The garden header's Threads: all four, with no Other Threads heading and no New Thread.
            AnyView(ThreadsSheet(session: home, roomID: PreviewFixtures.gardenRoomID, open: { _ in }, newThread: {}))
        case .offline, .offlineUnavailable:
            // With no network: the busy room as kept, with the Offline pill and what waits to send in
            // place; a room never loaded says when it will.
            AnyView(offline.session(for: PreviewFixtures.homeID).map { session in
                NavigationStack {
                    TimelineView(session: session, roomID: screen == .offline ? PreviewFixtures.busyRoomID : PreviewFixtures.gardenRoomID,
                                 reminders: offline.reminders, hidden: offline.hiddenDescriptions, roomEdits: offline.roomEdits, drafts: Drafts())
                }
                .environment(\.shotPins, ShotPins(scrollTo: "bottom"))
                .environment(\.heldPaneLoading, screen.heldLoading)
            })
        case .offlineRooms:
            // The rooms list with no network: Offline under your name, and a mark on rooms with something waiting.
            AnyView(offline.session(for: PreviewFixtures.homeID).map { session in
                NavigationStack { RoomListView(session: session, selected: nil, open: { _ in }) }
            })
        case .backOnline:
            AnyView(NavigationStack { TimelineView(session: home, roomID: PreviewFixtures.busyRoomID, reminders: store.reminders, hidden: store.hiddenDescriptions, roomEdits: store.roomEdits, drafts: Drafts()) }
                .environment(\.heldPaneLoading, screen.heldLoading))
        case .roomsReconnecting:
            // Your own dot as the dashed ring while the connection comes back.
            AnyView(PhoneShot(store: store, server: home.record.id, returningFrom: PreviewFixtures.busyRoomID)
                .environment(\.heldAwayWords, "Reconnecting…"))
        }
    }

    /// The order the rooms list shots after the reordered ones read again.
    static func seedOrder(_ reordered: Bool, in store: SessionStore, home: ServerSession, firstListed: [String]) {
        guard let you = home.you?.userID else { return }
        let key = ArrangementKey(server: home.record.id, account: you)
        var order = firstListed
        if reordered {
            for roomID in ["kitchen", "random"] {
                order.removeAll { $0 == roomID }
                order.insert(roomID, at: 0)
            }
            order.removeAll { $0 == PreviewFixtures.directRoomID }
            order.append(PreviewFixtures.directRoomID)
        }
        store.roomArrangement.setOrder(order, key)
    }

    /// Home exported with its private rooms, as read back; without `media`, as if it named none.
    static func exported(_ home: ServerSession, media: Bool) -> Archive {
        var archive = (try? Archive(text: home.exportArchive(includingPrivate: true, now: PreviewFixtures.now).text)) ?? Archive()
        if !media { archive.media = [] }
        return archive
    }

    /// The busy room's last three messages picked, as select mode holds them.
    /// The stop ↑ from the empty composer lands on: the newest message.
    static func newestStop(_ session: ServerSession, _ roomID: String) -> String? {
        TimelineKeys.stops(session.timelineItems(roomID, lineBefore: nil)).last
    }

    static func lastThree(_ home: ServerSession) -> MessageSelection? {
        let ids = home.timeline(PreviewFixtures.busyRoomID).suffix(3).map(\.messageID)
        guard var selection = ids.first.map({ MessageSelection(roomID: PreviewFixtures.busyRoomID, first: $0) }) else { return nil }
        for id in ids.dropFirst() { _ = selection.toggle(id, order: []) }
        return selection
    }

    /// The editor on Sam's two photos, the first renamed.
    static func editedUploads(_ home: ServerSession) -> ComposerDraft? {
        guard let message = home.store.message(PreviewFixtures.editedUploadsID) else { return nil }
        var field = DraftField(editing: message, in: home)
        if let first = field.edit?.tiles.first { field.edit?.rename(first, to: "pot-lid.jpg") }
        return ComposerDraft(field: field)
    }

    /// Drafts holding one room's draft, for a shot of its composer.
    static func kept(_ session: ServerSession, _ roomID: String, _ draft: ComposerDraft) -> Drafts {
        Drafts([DraftKey(server: session.record.id, roomID: roomID): draft])
    }

    /// The drafts of the failed command shot, holding the draft its failure gave back.
    static let commandDrafts = Drafts()

    /// Runs `/kick @dev` in ops once, as the composer does: the preview server refuses it.
    /// The outbox shot's two messages in the busy room: one the preview server refuses as too
    /// large, then one with a photo it never answers, which stays sending. Any other shot finds
    /// them gone, since the rows would stay in every later busy-room shot.
    static func seedOutbox(_ shown: Bool, home: ServerSession, staged: [StagedFile]) async {
        guard shown else {
            for item in home.outbox { try? home.discard(item.id) }
            return
        }
        guard home.outbox.isEmpty, let photo = staged.compactMap(\.attachment).first else { return }
        try? home.post(PreviewServer.refusedText, in: PreviewFixtures.busyRoomID)
        try? home.post(PreviewServer.heldText, in: PreviewFixtures.busyRoomID, attachments: [photo])
        for _ in 0..<100 where home.outbox.first?.state == .sending {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func seedCommandFailure(home: ServerSession) async {
        let key = DraftKey(server: home.record.id, roomID: "ops")
        guard commandDrafts[key].isEmpty else { return }
        let draft = ComposerDraft(field: DraftField(text: "/kick @Dev ", mentions: ["dev": "Dev"]))
        do {
            try await home.submit(draft, in: "ops")
        } catch let failure as CommandFailure {
            commandDrafts.restore(failure.draft, at: key)
        } catch {}
    }

    /// The drafts of the live typing shot, holding the live draft.
    static let liveDrafts = Drafts()

    /// Runs `/live` in the Load test thread as the composer does, then types into it. Each shot
    /// starts it again once its view shows, as leaving the last one's room finished it.
    static func seedLiveTyping(home: ServerSession) async {
        let key = DraftKey(server: home.record.id, roomID: PreviewFixtures.liveTextRoomID)
        let drafts = liveDrafts
        let live = LiveDraft(forget: { drafts[key] = ComposerDraft() }, restore: { drafts.restore(ComposerDraft(field: $0), at: key) })
        try? await home.submit(ComposerDraft(field: DraftField(text: "/live")), in: key.roomID, live: live)
        let field = DraftField(text: PreviewFixtures.liveTypingText)
        drafts[key] = ComposerDraft(field: field)
        home.typedLive(field, in: key.roomID)
    }

    /// A reminder an hour off on the busy room's last message from Bram, for its shot alone.
    /// Asks home's preview server for a refused reaction and a refused upload, once.
    static func seedWaits(home: ServerSession) async {
        guard home.sendWait == nil, let message = home.timeline(PreviewFixtures.busyRoomID).last else { return }
        // The upload first: once posting waits, the message with it would not go.
        let photo = Attachment(fileURL: URL(filePath: "/tmp/limited.png"), title: "limited.png", contentType: "image/png", byteCount: 10)
        try? await home.send("", in: PreviewFixtures.busyRoomID, attachments: [photo])
        try? await home.toggleReaction(PreviewServer.slowReaction, on: message.messageID)
    }

    /// Pauses home until resumed for the paused shots (the preview server echoes it), else resumes.
    /// A trusted site and two blocked ones for `hasSiteLists`, else none, so no other shot sees them.
    static func seedSites(_ shown: Bool, in store: SessionStore) {
        let settings = store.mediaSettings
        settings.update(policy: settings.policy, origins: shown ? ["https://cdn.example"] : [])
        for site in settings.blocked { settings.unblock(site) }
        if shown { settings.addBlocked("evildomain.example.com ads.example") }
    }

    static func seedPause(_ paused: Bool, home: ServerSession) async {
        guard (home.pause != nil) != paused else { return }
        try? await home.setPause(paused ? .untilChanged : nil)
        for _ in 0 ..< 100 where (home.pause != nil) != paused { try? await Task.sleep(for: .milliseconds(10)) }
    }

    static func seedReminder(_ shown: Bool, in store: SessionStore, home: ServerSession) async {
        guard let message = home.timeline(PreviewFixtures.busyRoomID).last(where: { $0.from.userID == "bram" }) else { return }
        let key = home.reminderKey(for: message)
        if shown { store.reminders.set(Reminder(key: key, due: .now.addingTimeInterval(3630))) } else { store.reminders.remove(key) }
    }

    static func capture(_ scene: UIWindowScene, to url: URL) {
        guard let window = scene.windows.first else { return }
        window.makeKey()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: url)
    }

    /// A theme a shot is taken in, other than the saved Apron, and what its file name says.
    struct Look {
        var label: String?
        var preferences: AppearancePreferences
        /// Drawn in this first, then given `preferences`' theme without being made again.
        var drawnIn: ResolvedTheme?

        static func premade(_ theme: PremadeTheme) -> Look { Look(label: theme.id, preferences: AppearancePreferences(theme: theme.id)) }

        static let custom = Look(label: "custom", preferences: AppearancePreferences(theme: AppearancePreferences.custom, customCSS: customCSS))
        static let switched = Look(label: "switched-linocut", preferences: AppearancePreferences(theme: "linocut"), drawnIn: .apron)

        /// The Appearance shots: Ferrous chosen, and Custom with its CSS open.
        static func seeded(_ screen: Screen) -> Look? {
            switch screen {
            case .appearance: Look(preferences: AppearancePreferences(theme: "ferrous"))
            case .appearanceCustom: Look(preferences: custom.preferences)
            default: nil
            }
        }

        /// A custom theme as someone might paste it from apron-web: base colors, a face, a radius,
        /// and two tokens iOS has no use for.
        static let customCSS = """
        :root {
        \t/* Interface */
        \t--font-sans: ui-rounded, var(--font-sans-system);
        \t/* Messages */
        \t--font-chat: var(--font-sans);
        \t/* Code, embeds and commands */
        \t--font-mono: var(--font-mono-system);
        \t/* Sea glass */
        \t--base-ground: light-dark(#eef6f3, #10201c);
        \t--base-ink: light-dark(#14302a, #dcefe9);
        \t--base-accent: light-dark(#0f6b5c, #5fd3bd);
        \t--base-link: light-dark(#235a9c, #8cbcf0);
        \t--radius-md: 14px;
        \t--z-menu: 9;
        \t--font-emoji: "Noto Color Emoji";
        }

        """
    }

    /// WCAG 2 contrast of the text tokens on the grounds they sit on, per mode, for each premade
    /// theme by id.
    static func writeContrast(to url: URL) {
        let pairs: [(String, String, String)] = [
            ("ink on timeline", "--ink", "--bg-100"), ("ink-muted on timeline", "--ink-muted", "--bg-100"),
            ("ink-muted on chrome", "--ink-muted", "--bg-000"), ("ink on raised", "--ink", "--bg-200"),
            ("ink-muted on rail", "--ink-muted", "--bg-rail"),
            ("on-accent on accent", "--on-accent", "--accent"), ("accent on timeline", "--accent", "--bg-100"),
            ("denim on denim-soft", "--denim", "--denim-soft"), ("denim on timeline", "--denim", "--bg-100"),
            ("ink on accent-soft", "--ink", "--accent-soft"), ("private on private-soft", "--private", "--private-soft"),
            ("danger on timeline", "--danger", "--bg-100"), ("line-strong on timeline", "--line-strong", "--bg-100"),
        ]
        func ratio(_ a: RGBA, _ b: RGBA) -> JSONValue { .number(String(format: "%.2f", a.contrast(with: b))) }
        var report: [String: JSONValue] = [:]
        for premade in PremadeTheme.all {
            guard let theme = PremadeTheme.resolved[premade.id] else { continue }
            report[premade.id] = .array(pairs.map { name, text, ground in
                let (t, g) = (theme.color(text), theme.color(ground))
                return ["pair": .string(name), "dark": ratio(t.dark, g.dark), "light": ratio(t.light, g.light)]
            })
        }
        try? JSONValue.object(report).serializedData().write(to: url)
    }
}

/// Answers the fixtures' hosted files (`PreviewFixtures.fileURL`) with generated media, and
/// stages the composer's attachments, so the media screens render without a network.
final class FixtureMedia: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        ["home.example", "demo.apron.example", "shazow.net", "evildomain.example.com", "video.example"].contains(request.url?.host())
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.absoluteString == PreviewFixtures.unreachableImageURL {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let path = request.url?.path() ?? ""
        let photo: Data? = if [PreviewFixtures.demoAvatarURL, PreviewFixtures.externalImageURL].contains(request.url?.absoluteString) || path == "/emoji/apron" {
            Self.icon()
        } else if path.hasPrefix("/emoji/") {
            Self.emoji(path.dropFirst("/emoji/".count))
        } else if path.contains("embed_1/") {
            Self.photo(CGSize(width: 1600, height: 1200), hue: 0.02)
        } else if path.contains("embed_6/") {
            Self.photo(CGSize(width: 1200, height: 630), hue: 0.58)
        } else if path.contains("embed_7/") {
            Self.photo(CGSize(width: 1200, height: 630), hue: 0.75)
        } else if path.contains("embed_9/") {
            Self.photo(CGSize(width: 1200, height: 630), hue: 0.95)
        } else if path.contains("embed_10/") {
            Self.photo(CGSize(width: 1200, height: 1600), hue: 0.58)
        } else if path.contains("embed_11/") {
            Self.photo(CGSize(width: 1600, height: 1200), hue: 0.58)
        } else {
            nil
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": photo == nil ? "application/octet-stream" : "image/jpeg"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: photo ?? Data("fixture".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// What this device would fetch for the busy room's bare wiki link.
    static let wikiPreview = LinkPreview(title: "Release 0.2 · ladle wiki", site: "git.example",
                                         image: photo(CGSize(width: 840, height: 440), hue: 0.33))

    /// A still life: a table, a wall, and a round enamel pot in the given hue.
    static func photo(_ size: CGSize, hue: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            let c = context.cgContext
            UIColor(hue: 0.1, saturation: 0.15, brightness: 0.85, alpha: 1).setFill()
            c.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: 0.08, saturation: 0.45, brightness: 0.45, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: size.height * 0.62, width: size.width, height: size.height * 0.38))
            let w = size.width * 0.42, h = size.height * 0.38
            let body = CGRect(x: (size.width - w) / 2, y: size.height * 0.34, width: w, height: h)
            UIColor(white: 0, alpha: 0.18).setFill()
            c.fillEllipse(in: CGRect(x: body.minX - 20, y: body.maxY - 30, width: w + 40, height: 60))
            UIColor(hue: hue, saturation: 0.8, brightness: 0.75, alpha: 1).setFill()
            c.fill(CGRect(x: body.minX, y: body.minY, width: w, height: h).insetBy(dx: 0, dy: 20))
            c.fillEllipse(in: CGRect(x: body.minX, y: body.maxY - 60, width: w, height: 80))
            UIColor(hue: hue, saturation: 0.85, brightness: 0.6, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: body.minX - 10, y: body.minY - 10, width: w + 20, height: 60))
            UIColor.black.withAlphaComponent(0.75).setFill()
            c.fill(CGRect(x: size.width / 2 - 40, y: body.minY - 46, width: 80, height: 36))
            UIColor.white.withAlphaComponent(0.35).setFill()
            c.fillEllipse(in: CGRect(x: body.minX + w * 0.12, y: body.minY + 60, width: w * 0.12, height: h * 0.45))
        }
    }

    /// A server icon: a rust square with a cream bowl.
    static func icon() -> Data {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(red: 0.72, green: 0.33, blue: 0.2, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.98, green: 0.94, blue: 0.86, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 56, y: 96, width: 144, height: 104))
            context.fill(CGRect(x: 120, y: 40, width: 16, height: 80))
        }
    }

    /// The fixture catalog's other emoji: a parrot in motion (a still copy in grey) and a wide
    /// squirrel's hat.
    static func emoji(_ name: Substring) -> Data {
        let size = name == "shipit" ? CGSize(width: 128, height: 64) : CGSize(width: 128, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let c = context.cgContext
            switch name {
            case "shipit":
                UIColor(red: 0.45, green: 0.3, blue: 0.2, alpha: 1).setFill()
                c.fillEllipse(in: CGRect(x: 8, y: 40, width: 112, height: 20))
                c.fill(CGRect(x: 36, y: 6, width: 56, height: 44))
            default:
                (name == "partyparrot" ? UIColor(red: 0.2, green: 0.75, blue: 0.35, alpha: 1) : UIColor.gray).setFill()
                c.fillEllipse(in: CGRect(x: 14, y: 14, width: 100, height: 100))
                UIColor(red: 0.98, green: 0.7, blue: 0.1, alpha: 1).setFill()
                c.fill(CGRect(x: 84, y: 52, width: 36, height: 20))
            }
        }
    }

    /// The draft's files: two photos, a PDF, and one still being prepared.
    @MainActor
    /// Six seconds of a voice: a tone rising and falling in syllables, as AAC in an `.m4a`.
    static func voiceNote() -> StagedFile {
        let url = URL.temporaryDirectory.appending(path: "ladle-shots-staged/Voice note.m4a")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let rate = 22_050.0, frames = AVAudioFrameCount(rate * 6)
        if let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
           let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
           let file = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]) {
            buffer.frameLength = frames
            let samples = buffer.floatChannelData![0]
            for i in 0 ..< Int(frames) {
                let t = Double(i) / rate
                let syllables = max(0, sin(t * 2 * .pi * 1.7)) * (0.35 + 0.65 * abs(sin(t * 0.9)))
                samples[i] = Float(sin(t * 2 * .pi * 220) * syllables * 0.8)
            }
            try? file.write(from: buffer)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return StagedFile(name: "Voice note.m4a", phase: .ready(Attachment(fileURL: url, title: "Voice note.m4a", contentType: "audio/mp4", byteCount: size)))
    }

    static func stagedAttachments() -> [StagedFile] {
        let folder = URL.temporaryDirectory.appending(path: "ladle-shots-staged", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, _ data: Data, _ type: String, _ size: CGSize? = nil) -> StagedFile {
            let url = folder.appending(path: name)
            try? data.write(to: url)
            let attachment = Attachment(fileURL: url, title: name, contentType: type, byteCount: data.count,
                                        pixelWidth: size.map { Int($0.width) }, pixelHeight: size.map { Int($0.height) })
            return StagedFile(name: name, phase: .ready(attachment))
        }
        return [
            file("IMG_4021.jpg", photo(CGSize(width: 1200, height: 1600), hue: 0.58), "image/jpeg", CGSize(width: 1200, height: 1600)),
            file("IMG_4022.jpg", photo(CGSize(width: 1600, height: 1200), hue: 0.58), "image/jpeg", CGSize(width: 1600, height: 1200)),
            file("receipt-flea-market.pdf", Data(count: 48_213), "application/pdf"),
            StagedFile(name: "IMG_4023.HEIC", phase: .preparing),
        ]
    }
}

/// A room of an export, read through its archive server, signed in as the viewer.
struct ArchiveTimelineShot: View {
    let archive: Archive
    let roomID: String
    @State private var session: ServerSession?

    var body: some View {
        NavigationStack {
            if let session {
                TimelineView(session: session, roomID: roomID, reminders: Reminders(store: InMemoryReminderStore()),
                             hidden: HiddenDescriptions(), roomEdits: RoomEditDrafts(), drafts: Drafts())
            }
        }
        .environment(\.fetchesLinkPreviews, false)
        .task {
            let reader = ServerSession.reading(archive, withImages: false)
            reader.start()
            for _ in 0 ..< 200 where reader.status != .signedOut { try? await Task.sleep(for: .milliseconds(5)) }
            _ = try? await reader.signIn(.guest(name: nil))
            session = reader
        }
    }
}

/// The iPhone's `PhoneLayout` on a server's rooms list, as the app's stack builds it, having
/// opened `returningFrom` and gone Back, so no selection reaches the list but what it keeps.
struct PhoneShot: View {
    let store: SessionStore
    let server: UUID
    var returningFrom: String?
    @State private var path: [PhoneLayout.Route] = []

    var body: some View {
        PhoneLayout(store: store, path: $path, serverID: .constant(nil), roomID: .constant(nil), place: .constant(nil), connecting: .constant(nil))
            .task {
                path = [.server(server)] + (returningFrom.map { [.room(server, $0)] } ?? [])
                guard returningFrom != nil else { return }
                try? await Task.sleep(for: .milliseconds(400))
                path = [.server(server)]
            }
    }
}

/// A file in the temporary folder for a viewer to read.
@MainActor
private func shotFile(_ name: String, _ text: String) -> URL {
    let url = URL.temporaryDirectory.appending(path: name)
    try? Data(text.utf8).write(to: url)
    return url
}

/// The pinned description's three cases (#246, #319), stacked: cut and folded, cut and opened, short.
private struct DescriptionPreviewShot: View {
    let session: ServerSession
    @State private var folded = false
    @State private var opened = true
    @State private var short = false
    private let long = "Ship Friday, then freeze. Release notes go in the Docs thread, one line per change, newest first. "
        + "Screenshots for the App Store come from the shots target, both themes. Questions about the icon go to Eun-ji, "
        + "and anything about the server's limits to Ada before Thursday.\n\n"
        + "The beta goes to the kitchen first, then the garden. Crash reports land in #ops; triage them by Monday, "
        + "oldest first, and close what the release fixed."

    var body: some View {
        VStack(spacing: Tokens.Space.s4) {
            PinnedDescription(text: long, thread: false, session: session, open: $folded, edit: {}, dismiss: {})
            PinnedDescription(text: long, thread: false, session: session, open: $opened, edit: {}, dismiss: {})
            PinnedDescription(text: "Pots, pans and plates", thread: false, session: session, open: $short, dismiss: {})
            Spacer()
        }
        .padding(Tokens.Space.s4)
        .background(Palette.timeline)
    }
}
