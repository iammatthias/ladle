@testable import ApronKit
import Foundation
import Synchronization
import XCTest

/// What you do while away waits in the outbox, shows at once, and goes in order at the next
/// sign-in as the requests it was queued as (apron-web #338, #350).
@MainActor
final class OfflineQueueTests: ScriptedSessionCase {
    private var socket: FakeTransport!
    private var directory: URL!
    /// The launch's token store; a relaunch starts with none, signed out.
    private var tokens = InMemoryTokenStore()
    /// The bearer token this account signs in with, distinct enough to search a file for.
    private let secret = "tok-5c1e9a7f3b2d"
    private let capabilities = ["history", "edit", "rooms", "reactions", "status", "activity"]

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "outbox-\(UUID().uuidString)")
        makeQueueSession()
        socket = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(socket, token: secret)
        await socket.deliver(message("200", from: "bo", "hello"))
        await socket.deliver(message("201", from: "ada", "mine"))
        await socket.deliver(["method": "reactions", "params": ["message_id": "200", "log_id": "202", "room_id": "general",
                                                                "reactions": [["from": ["user_id": "ada"], "emojis": ["👍"]]]]])
        await eventually("messages") { session.store.reactions(on: LogID("200")!) != nil && session.store.message(LogID("201")!) != nil }
    }

    override func tearDown() async throws {
        await session.stop()
        lockOutbox(false)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Makes the outbox's directory read-only, so no file can be made or removed in it, as on a
    /// device that refuses a new file, and with `file` the file itself, so nothing can be saved.
    private func lockOutbox(_ locked: Bool = true, file: Bool = false) {
        let folder = outboxURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: locked && file ? 0o400 : 0o600], ofItemAtPath: outboxURL.path)
        try? FileManager.default.setAttributes([.posixPermissions: locked ? 0o500 : 0o700], ofItemAtPath: folder.path)
    }

    private func makeQueueSession(requestTimeout: Duration = Connection.defaultRequestTimeout) {
        let file = OutboxFile(directory: directory, id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!)
        makeSession { $0.requestTimeout = requestTimeout }
        tokens = InMemoryTokenStore()
        session = ServerSession(record: session.record, tokens: tokens, outboxFile: file, environment: session.environment)
    }

    private var outboxURL: URL { directory.appending(path: "Outbox/00000000-0000-0000-0000-000000000009.json") }

    private func message(_ id: String, from userID: String, _ text: String, deleted: Bool = false) -> JSONValue {
        var params: [String: JSONValue] = ["message_id": .string(id), "log_id": .string(id), "room_id": "general",
                                           "from": ["user_id": .string(userID), "name": .string(userID)], "body": ["text": .string(text)]]
        if deleted { params["deleted"] = true }
        return ["method": "message", "params": .object(params)]
    }

    private func goAway() async {
        await socket.dropFromServer()
        await eventually("away") { session.queuesWhileAway }
    }

    /// Reconnects on a new socket and signs back in, `meanwhile` arriving between the auth result
    /// and the room list's, as notifications do once the server has signed you in.
    private func comeBack(meanwhile: [JSONValue] = [], offering extra: [String] = []) async throws -> FakeTransport {
        let joined: JSONValue = [["room_id": "general", "log_id": "100", "title": "General"]]
        let next = queueTransport(capabilities: capabilities + extra)
        clock.release()
        let opening = await sent(next, count: 2)
        let auth = try JSONValue(parsing: opening[0])["id"]!.stringValue!
        let list = try JSONValue(parsing: opening[1])["id"]!.stringValue!
        await next.deliver(["id": .string(auth), "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        for frame in meanwhile { await next.deliver(frame) }
        await next.deliver(["id": .string(list), "result": ["joined": joined]])
        await eventually("signed in again") { session.status == .signedIn }
        return next
    }

    private func frames(after count: Int, on transport: FakeTransport, expecting more: Int) async -> [JSONValue] {
        await sent(transport, count: count + more).dropFirst(count).map { try! JSONValue(parsing: $0) }
    }

    private func answer(_ frame: JSONValue, on transport: FakeTransport, _ result: JSONValue = [:]) async {
        await transport.deliver(["id": frame["id"]!, "result": result])
    }

    private func requests(_ frames: [JSONValue]) -> [String] {
        frames.map { frame in
            let method = frame["method"]?.stringValue ?? "?"
            var params = frame["params"]?.objectValue ?? [:]
            params.removeValue(forKey: "body")
            let keys = params.keys.sorted().map { "\($0)=\(params[$0]!.serialized())" }
            return ([method] + keys).joined(separator: " ")
        }
    }

    func testWhatYouDoAwayShowsAtOnceAndGoesInOrderAtTheNextSignIn() async throws {
        let mine = try XCTUnwrap(session.store.message(LogID("201")!))
        let sentBefore = await socket.sentLog.count
        await goAway()
        XCTAssertEqual(MessageMenu(mine, in: session).editable, true, "Edit and Delete are offered while away")

        try session.post("later", in: "general")
        try await session.toggleReaction("🎉", on: LogID("200")!)
        try await session.edit(MessageEdit(mine), text: "mine, edited", mentions: [])
        try await session.setMute("random", .untilChanged)
        try await session.join("lobby")
        await session.markRead("general", through: LogID("201")!)

        XCTAssertEqual(session.shownReactions(on: LogID("200")!)?.map(\.emoji), ["🎉", "👍"], "your set as it will be")
        XCTAssertEqual(session.timeline("general").map(\.plainText), ["hello", "mine, edited"], "the edit in place")
        XCTAssertEqual(session.mute(of: "random"), .own(.untilChanged), "the mute shows at once")
        XCTAssertEqual(session.outbox.map { session.words(for: $0) },
                       ["Sends once reconnected", "Reacts once reconnected", "Saves once reconnected", "Mutes once reconnected", "Joins once reconnected"])
        XCTAssertTrue(session.hasQueued(in: "general"))
        XCTAssertEqual(session.readPositions["general"], LogID("201"), "read while away moves the position here")
        let sentAway = await socket.sentLog.count
        XCTAssertEqual(sentAway, sentBefore, "nothing went while away")

        let next = try await comeBack()
        var frames: [JSONValue] = []
        // One action at a time, each answered before the next goes.
        for _ in 0..<5 {
            let frame = await self.frames(after: 2 + frames.count, on: next, expecting: 1)[0]
            frames.append(frame)
            if frame["method"] == "message", frame["params"]?["message_id"] == nil {
                await answer(frame, on: next, ["message_id": "300"])
            } else if frame["method"] != "activity" {
                await answer(frame, on: next)
            }
        }
        XCTAssertEqual(requests(frames).sorted { $0.hasPrefix("activity") && !$1.hasPrefix("activity") }, [
            #"activity read_message_id="201" room_id="general""#,
            #"message room_id="general""#,
            #"reactions emojis=["👍","🎉"] message_id="200""#,
            #"message message_id="201" room_id="general""#,
            #"status mute=true room_id="random""#,
        ], "the cursor read away goes at sign-in, then the queue in order")
        let joinFrame = await self.frames(after: 7, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([joinFrame]), [#"room_join room_id="lobby""#])
        await answer(joinFrame, on: next)
        await eventually("drained") { session.outbox.allSatisfy { $0.sentID != nil } }
        await next.deliver(message("302", from: "bo", "welcome back"))
        await eventually("bo's message") { session.store.message(LogID("302")!) != nil }
        let input = session.paneLoadingInput("general")
        XCTAssertEqual([input.came, input.sent], [1, 5], "Back online counts what came from others and what went")
        XCTAssertFalse(input.queueBusy)
        XCTAssertEqual(frames[1...].compactMap { $0["id"]?.stringValue }.allSatisfy { $0.hasPrefix("q-") }, true, "each under its queued id")
    }

    func testAReactionQueuedInARoomYouOnlyReadJoinsItBeforeItGoes() async throws {
        await socket.deliver(["method": "message", "params": ["message_id": "400", "log_id": "400", "room_id": "other",
                                                              "from": ["user_id": "bo"], "body": ["text": "elsewhere"]]])
        await eventually("the other room's message") { session.store.message(LogID("400")!) != nil }
        await goAway()
        try await session.toggleReaction("👍", on: LogID("400")!)

        let next = try await comeBack()
        let join = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([join]), [#"room_join room_id="other""#], "joined first, or the reaction would not come back (apron-web #378)")
        await answer(join, on: next)
        let reaction = await frames(after: 3, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([reaction]), [#"reactions emojis=["👍"] message_id="400""#])
        await answer(reaction, on: next)
        await eventually("drained") { session.outbox.isEmpty }
    }

    func testUndoingAReactionWhileItsRoomIsBeingJoinedSendsTheCorrectionAfterIt() async throws {
        await socket.deliver(["method": "message", "params": ["message_id": "400", "log_id": "400", "room_id": "other",
                                                              "from": ["user_id": "bo"], "body": ["text": "elsewhere"]]])
        await eventually("the other room's message") { session.store.message(LogID("400")!) != nil }
        await goAway()
        try await session.toggleReaction("👍", on: LogID("400")!)

        let next = try await comeBack()
        let join = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([join]), [#"room_join room_id="other""#])
        try await session.toggleReaction("👍", on: LogID("400")!)
        XCTAssertEqual(session.shownReactions(on: LogID("400")!)?.map(\.emoji) ?? [], [], "the undo shows at once")

        await answer(join, on: next)
        let reaction = await frames(after: 3, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([reaction]), [#"reactions emojis=["👍"] message_id="400""#], "taken by the drain, it can't be called back")
        await answer(reaction, on: next)
        // No membership record came back, so the room still reads as not joined.
        let rejoin = await frames(after: 4, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([rejoin]), [#"room_join room_id="other""#])
        await answer(rejoin, on: next)
        let correction = await frames(after: 5, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([correction]), [#"reactions emojis=[] message_id="400""#], "the undo goes after it as the whole set (§4.7)")
        await answer(correction, on: next)
        await eventually("drained") { session.outbox.isEmpty }
    }

    func testChangesToTheSameThingMergeWhileTheyWait() async throws {
        let mine = try XCTUnwrap(session.store.message(LogID("201")!))
        await goAway()
        try await session.toggleReaction("🎉", on: LogID("200")!)
        try await session.toggleReaction("🎉", on: LogID("200")!)
        XCTAssertTrue(session.outbox.isEmpty, "back to the server's set, nothing waits")

        try await session.toggleReaction("👍", on: LogID("200")!)
        try await session.toggleReaction("🎉", on: LogID("200")!)
        XCTAssertEqual(session.outbox.map(\.kind), [.reactions(on: LogID("200")!, in: "general", emojis: ["🎉"])], "one set per message")

        try await session.edit(MessageEdit(mine), text: "first", mentions: [])
        try await session.edit(MessageEdit(mine), text: "second", mentions: [])
        XCTAssertEqual(session.queued(on: LogID("201")!).count, 1, "a second edit replaces the first")
        XCTAssertEqual(session.timeline("general").last?.plainText, "second")

        try await session.delete(mine)
        XCTAssertEqual(session.queued(on: LogID("201")!).map(\.kind), [.delete(mine)], "a delete drops the edits waiting for its message")

        try await session.join("lobby")
        try await session.leave("lobby")
        XCTAssertFalse(session.outbox.contains { $0.roomID == "lobby" }, "a join and a leave cancel out")
    }

    func testTheQueueSurvivesARelaunchAndGoesAsTheSameRequests() async throws {
        await goAway()
        let mine = try XCTUnwrap(session.store.message(LogID("201")!))
        let theirs = try XCTUnwrap(session.store.message(LogID("200")!))
        try session.post("kept", in: "general", replyTo: LogID("200"), mentions: ["bo"])
        try await session.toggleReaction("🎉", on: LogID("200")!)
        try await session.setPause(.untilChanged)
        try await session.edit(MessageEdit(mine), text: "mine, *edited*", mentions: ["bo"])
        try await session.delete(theirs)
        try await session.join("lobby")
        try await session.leave("random")
        try await session.setMute("general", .at(now.addingTimeInterval(3600.25)))
        try await session.toggleReaction("👀", on: LogID("201")!)
        _ = try await session.createRoom(title: "Plans", description: "Next week")
        _ = try await session.createRoom(title: "Deploy", parentRoomID: "general")
        session.outbox[2].requestID = "q-retried"  // as Retry leaves a refused action
        let queued = session.outbox
        await session.stop()
        XCTAssertEqual(try tokens.token(for: session.record.id), secret, "the account's token is the one searched for")

        makeQueueSession()
        XCTAssertEqual(session.outbox, queued, "read back from the file as it was")
        let json = try JSONValue(parsing: Data(contentsOf: directory.appending(path: "Outbox/00000000-0000-0000-0000-000000000009.json")))
        XCTAssertEqual(json["actions"]?.arrayValue?.compactMap { $0["kind"]?.stringValue },
                       ["message", "mute", "edit", "delete", "join", "leave", "mute", "reactions", "create_room", "create_room"],
                       "the delete took the reaction set waiting on its message")
        let bytes = try String(decoding: Data(contentsOf: outboxURL), as: UTF8.self)
        XCTAssertFalse(bytes.contains(secret), "no token anywhere in the file")
        XCTAssertEqual(session.outbox[2].requestID, "q-retried", "a retried action keeps its new request id")

        let next = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(next, token: secret)
        var sent: [JSONValue] = []
        for _ in queued {
            let frame = await frames(after: 2 + sent.count, on: next, expecting: 1)[0]
            sent.append(frame)
            let result: JSONValue = switch frame["method"]?.stringValue {
            case "message" where frame["params"]?["message_id"] == nil: ["message_id": "300"]
            case "room_set": ["room_id": .string("made-\(sent.count)")]
            default: [:]
            }
            await answer(frame, on: next, result)
        }
        XCTAssertEqual(sent.compactMap { $0["id"]?.stringValue }, queued.map(\.requestID), "each restored action goes, in order, as its request")
        XCTAssertEqual(sent.map { $0["method"]?.stringValue ?? "?" },
                       ["message", "status", "message", "message", "room_join", "room_leave", "status", "reactions", "room_set", "room_set"])
        XCTAssertEqual(sent[0]["params"]?["reply_to"], ["message_id": "200"])
        XCTAssertEqual(sent[0]["params"]?["body"]?["text"], "kept")
        await eventually("drained") { session.outbox.allSatisfy { $0.sentID != nil } }
        XCTAssertEqual(session.outbox.map(\.sentID), [LogID("300")], "only the sent message's row is left, handing over")
        XCTAssertEqual(session.queueSent, queued.count)
    }

    func testAQueuedMessageGoesAsTheMessageItWasWrittenAsWhateverTheServerOffersLater() async throws {
        await goAway()
        _ = try await session.submit(ComposerDraft(field: DraftField(text: "/kick alice")), in: "general")
        XCTAssertEqual(session.outbox.count, 1, "without `command`, slash text is a message and queues")

        let commanding = try await comeBack(offering: ["command"])
        let first = await frames(after: 2, on: commanding, expecting: 1)[0]
        XCTAssertEqual(first["method"], "message", "a server offering `command` later does not make it one")
        XCTAssertEqual(first["params"]?["body"]?["text"], "/kick alice")
        await answer(first, on: commanding, ["message_id": "300"])
        await eventually("sent") { session.outbox.allSatisfy { $0.sentID != nil } }

        _ = try await session.submit(ComposerDraft(field: DraftField(text: "//slash")), in: "general")
        let second = await frames(after: 3, on: commanding, expecting: 1)[0]
        XCTAssertEqual(second["params"]?["body"]?["text"], "/slash", "with `command`, `//` loses a slash")
        await commanding.dropFromServer()
        await eventually("away again") { session.status != .signedIn }

        socket = commanding
        let plain = try await comeBack()
        let again = await frames(after: 2, on: plain, expecting: 1)[0]
        XCTAssertEqual(again, second, "the same request again, not the text read anew without `command` (§1.2)")
    }

    func testTheSameWordsFromAnotherDeviceNeverStandInForTheResult() async throws {
        let before = await socket.sentLog.count
        try session.post("on my way", in: "general")
        let frame = await frames(after: before, on: socket, expecting: 1)[0]
        XCTAssertEqual(frame["method"], "message")
        await socket.deliver(message("500", from: "ada", "on my way"))
        await eventually("the other device's message") { session.store.message(LogID("500")!) != nil }
        XCTAssertEqual(session.outbox.map(\.state), [.sending], "only the request's own result says it went")
        let kept = try String(decoding: Data(contentsOf: outboxURL), as: UTF8.self)
        XCTAssertTrue(kept.contains(frame["id"]!.stringValue!), "still kept on disk until the result")

        await socket.dropFromServer()
        await eventually("away") { session.status != .signedIn }
        let next = try await comeBack()
        let again = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(again, frame, "it goes again as the same request (§1.2)")
        await answer(again, on: next, ["message_id": "501"])
        await eventually("sent") { session.outbox.map(\.state) == [.sent(LogID("501")!)] }
    }

    func testAnActionTheServerNeverAnswersGoesAgainAsItselfThenWaitsForYouAndTheRestGoesOn() async throws {
        await session.stop()
        makeQueueSession(requestTimeout: .milliseconds(100))
        let quiet = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(quiet)
        func posts() async -> [JSONValue] {
            await quiet.sentLog.map { try! JSONValue(parsing: $0) }.filter { $0["method"] == "message" }
        }
        try session.post("unanswered", in: "general")
        try session.post("behind it", in: "general")

        await eventually("the second message goes") { await posts().count == ServerSession.unansweredTries + 1 }
        let sends = await posts()
        let first = sends[0]
        XCTAssertEqual(first["params"]?["body"]?["text"], "unanswered")
        XCTAssertEqual(Array(sends.prefix(ServerSession.unansweredTries)), Array(repeating: first, count: ServerSession.unansweredTries),
                       "each time the same request (§1.2)")
        XCTAssertEqual(sends.last?["params"]?["body"]?["text"], "behind it", "the rest goes on")
        XCTAssertEqual(session.words(for: session.outbox[0]), "Not sent. No answer from the server.")
        await quiet.deliver(["id": sends.last!["id"]!, "result": ["message_id": "300"]])
        await eventually("the second sent") { session.outbox.last?.sentID == LogID("300") }

        try session.retry(session.outbox[0].id)
        await eventually("asked again") { await posts().count == ServerSession.unansweredTries + 2 }
        let retried = await posts().last
        XCTAssertEqual(retried, first, "it may have gone through, so Retry asks as the same request")
        await quiet.deliver(["id": first["id"]!, "result": ["message_id": "301"]])
        await eventually("sent") { session.outbox.allSatisfy { $0.sentID != nil } }
    }

    func testAMessageTheDeviceCannotKeepIsNotQueuedAndItsDraftComesBack() async throws {
        await goAway()
        try await session.setPause(.untilChanged)
        lockOutbox(file: true)
        let draft = ComposerDraft(field: DraftField(text: "not kept"))
        do {
            _ = try await session.submit(draft, in: "general")
            XCTFail("a message the device could not keep is not taken")
        } catch let failure as CommandFailure {
            XCTAssertEqual(failure.draft, draft, "the composer gets its draft back")
        }
        XCTAssertEqual(session.outbox.map(\.kind), [.mute(nil, .untilChanged)], "only what was kept waits")
        XCTAssertEqual(session.outbox.map { session.words(for: $0) }, ["Pauses once reconnected"], "what waits is still kept")
        do {
            try await session.toggleReaction("🎉", on: LogID("200")!)
            XCTFail("a reaction the device could not keep is not taken either")
        } catch {
            XCTAssertEqual(errorText(error), "This device couldn’t save it to send later.")
        }
        XCTAssertEqual(session.outbox.count, 1)
    }

    func testAWriteTheDeviceRefusesLeavesTheLastSavedQueueWholeAndWhatWentGoesAgainAsItself() async throws {
        await goAway()
        try await session.setPause(.untilChanged)
        try await session.setMute("random", .untilChanged)
        let saved = try Data(contentsOf: outboxURL)
        let queued = session.outbox
        lockOutbox()
        let next = try await comeBack()
        let pause = await frames(after: 2, on: next, expecting: 1)[0]
        await answer(pause, on: next)
        let mute = await frames(after: 3, on: next, expecting: 1)[0]
        await next.deliver(["id": mute["id"]!, "error": ["code": -32001, "message": "Not now"]])
        await eventually("refused") { session.outbox.first?.isFailed == true }
        await session.stop()
        XCTAssertEqual(try Data(contentsOf: outboxURL), saved, "the file is the last whole save, never one written over in place")

        lockOutbox(false)
        makeQueueSession()
        XCTAssertEqual(session.outbox, queued, "read back as last saved")
        let again = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(again)
        let first = await frames(after: 2, on: again, expecting: 1)[0]
        XCTAssertEqual(first, pause, "what went goes again as the same request, which the server can tell (§1.2)")
    }

    func testAnOutboxThatCannotBeReadIsSetAsideAndSaid() async throws {
        await session.stop()
        let torn = Data(#"{"version":2,"actions":[{"id":"q-1","kind":"mess"#.utf8)
        try FileManager.default.createDirectory(at: outboxURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try torn.write(to: outboxURL)
        makeQueueSession()
        XCTAssertEqual(session.outbox, [])
        XCTAssertTrue(session.outboxUnreadable, "said, not read as an empty queue")
        let aside = outboxURL.deletingPathExtension().appendingPathExtension("unreadable.json")
        XCTAssertEqual(try Data(contentsOf: aside), torn, "kept as it was")
        try session.post("after", in: "general")
        XCTAssertEqual(try Data(contentsOf: aside), torn, "a later save leaves it")
        await session.signOut()
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path), "signing out deletes it with what waits")
        XCTAssertFalse(session.outboxUnreadable)
    }

    func testARetryOrATimedMuteGoesOnlyAsThisDeviceSavedIt() async throws {
        try session.post("refused", in: "general")
        let first = await frames(after: 2, on: socket, expecting: 1)[0]
        await socket.deliver(["id": first["id"]!, "error": ["code": -32001, "message": "Not now"]])
        await eventually("refused") { session.outbox.first?.isFailed == true }
        lockOutbox(file: true)
        XCTAssertThrowsError(try session.retry(session.outbox[0].id))
        try await Task.sleep(for: .milliseconds(200))
        var sent = await socket.sentLog.count
        XCTAssertEqual(sent, 3, "a Retry whose new request id this device couldn't save doesn't go")
        XCTAssertEqual(session.words(for: session.outbox[0]), "Not sent. Not now Not retried: this device couldn’t save the change.")

        await goAway()
        lockOutbox(false)
        try await session.setMute("random", .at(now.addingTimeInterval(3600)))
        lockOutbox(file: true)
        let next = try await comeBack()
        try await Task.sleep(for: .milliseconds(200))
        sent = await next.sentLog.count
        XCTAssertEqual(sent, 2, "nor a timed mute, whose seconds would be other at the next launch")
        await session.stop()

        lockOutbox(false)
        makeQueueSession()
        // A relaunch makes ids afresh (UUIDs in the app); the test's counter would start over
        // and hand the refused request's id back. Sign-in keeps the c1 and c2 it is answered as.
        var relaunched = session.environment
        let made = Mutex(0)
        relaunched.makeRequestID = { made.withLock { $0 += 1; return $0 <= 2 ? "c\($0)" : "relaunch-\($0)" } }
        session = ServerSession(record: session.record, tokens: tokens, outboxFile: OutboxFile(directory: directory, id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!),
                                environment: relaunched)
        let again = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(again)
        let mute = await frames(after: 2, on: again, expecting: 1)[0]
        XCTAssertEqual(mute["method"], "status", "the saved mute goes once it can")
        XCTAssertEqual(mute["params"]?["room_id"], "random")
        await again.deliver(["id": mute["id"]!, "result": [:]])
        let refused = try XCTUnwrap(session.outbox.first { $0.isFailed })
        try session.retry(refused.id)
        // Read before anything awaits, so before the drain can send: the new id is already saved.
        let newID = try XCTUnwrap(session.outbox.first { $0.id == refused.id }?.requestID)
        XCTAssertTrue(try String(decoding: Data(contentsOf: outboxURL), as: UTF8.self).contains(newID), "saved before it goes")
        let retried = await frames(after: 3, on: again, expecting: 1)[0]
        XCTAssertEqual(retried["id"]?.stringValue, newID)
        XCTAssertEqual(retried["method"], first["method"])
        XCTAssertEqual(retried["params"]?["body"]?["text"], "refused")
        XCTAssertNotEqual(retried["id"], first["id"], "a refused one asks again as a new request")
        let file = try String(decoding: Data(contentsOf: outboxURL), as: UTF8.self)
        XCTAssertTrue(file.contains(retried["id"]!.stringValue!), "saved before it went")
    }

    func testAnOutboxWithAnActionThatCannotBeReadIsSetAsideWhole() async throws {
        await session.stop()
        let folder = outboxURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let earlier = outboxURL.deletingPathExtension().appendingPathExtension("unreadable.json")
        try Data("earlier".utf8).write(to: earlier)
        let mixed = Data(#"{"version":2,"actions":[{"id":"q-1","request_id":"q-1","queued_at":1797000000,"kind":"join","room_id":"lobby"},{"id":"q-2","request_id":"q-2","queued_at":1797000000,"kind":"message"}]}"#.utf8)
        try mixed.write(to: outboxURL)
        makeQueueSession()
        XCTAssertEqual(session.outbox, [], "no half of a queue goes")
        XCTAssertTrue(session.outboxUnreadable)
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("unreadable") }
        XCTAssertEqual(aside.count, 2, "the one set aside before is kept too: \(aside)")
        XCTAssertEqual(try Data(contentsOf: earlier), Data("earlier".utf8))
        await session.signOut()
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(left, [], "signing out deletes every one")
    }

    func testADiscardTheDeviceCannotSaveKeepsTheRowAndSaysSo() async throws {
        await goAway()
        try await session.setPause(.untilChanged)
        let id = session.outbox[0].id
        lockOutbox(file: true)
        XCTAssertThrowsError(try session.discard(id)) { XCTAssertEqual(errorText($0), "This device couldn’t save it to send later.") }
        XCTAssertEqual(session.outbox.map(\.id), [id], "the row stays while the file still holds it")
        XCTAssertEqual(session.words(for: session.outbox[0]), "Pauses once reconnected Not discarded: this device couldn’t save the change.")
        await session.stop()
        lockOutbox(false)
        makeQueueSession()
        XCTAssertEqual(session.outbox.map(\.id), [id], "and it is what the next launch reads")
    }

    /// `Outbox/<id>.json` as a55c044's `OutboxFile.write` wrote it, before the file had a
    /// version: a message's raw composer text, a refused mute with the params it went with, and a
    /// join taken to go.
    private let unversionedOutbox = #"{"actions":[{"id":"q-slash","kind":"message","links":[],"mentions":[],"queued_at":1797000000.0,"request_id":"q-slash","room_id":"general","text":"//slash","user_id":"ada"},{"failed":"Not now","id":"q-mute","kind":"mute","queued_at":1797000000.0,"request_id":"q-mute","room_id":"random","sent_params":{"mute":true,"room_id":"random"},"until":true,"user_id":"ada"},{"id":"q-join","kind":"join","queued_at":1797000000.0,"request_id":"q-join","room_id":"lobby","sent_params":{"room_id":"lobby"},"user_id":"ada"}]}"#

    func testAnOutboxFromBeforeTheFileHadAVersionWaitsForYou() async throws {
        await session.stop()
        try FileManager.default.createDirectory(at: outboxURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(unversionedOutbox.utf8).write(to: outboxURL)
        makeQueueSession()
        XCTAssertEqual(session.outbox.map(\.id), ["q-slash", "q-mute", "q-join"])
        XCTAssertEqual(session.outbox.map { session.words(for: $0) },
                       ["Not sent. Queued by an earlier version of Ladle.", "Not changed. Not now", "Not joined. Queued by an earlier version of Ladle."],
                       "nothing goes until you choose")
        let next = queueTransport(capabilities: capabilities)
        session.start()
        try await signIn(next)
        try await Task.sleep(for: .milliseconds(100))
        let afterSignIn = await next.sentLog.count
        XCTAssertEqual(afterSignIn, 2, "only the sign-in and the room list went")

        try session.retry("q-mute")
        let mute = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertNotEqual(mute["id"], "q-mute", "a refused one asks again as a new request")
        await answer(mute, on: next)
        try session.retry("q-join")
        let join = await frames(after: 3, on: next, expecting: 1)[0]
        XCTAssertEqual(join["id"], "q-join", "one that may have gone through asks as itself (§1.2)")
        XCTAssertEqual(join["params"], ["room_id": "lobby"])
    }

    func testAnActionDoneWhoseFileCannotBeDeletedDoesNotComeBackAtTheNextLaunch() async throws {
        await goAway()
        try await session.setPause(.untilChanged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outboxURL.path))
        lockOutbox()
        let next = try await comeBack()
        let pause = await frames(after: 2, on: next, expecting: 1)[0]
        await answer(pause, on: next)
        await eventually("done") { session.outbox.isEmpty }
        await session.stop()

        makeQueueSession()
        XCTAssertEqual(session.outbox, [], "what went is not sent again")
    }

    func testAChangeTheDeviceCannotKeepSaysSoOnTheAction() async throws {
        await goAway()
        try await session.setPause(.untilChanged)
        lockOutbox(file: true)
        let next = try await comeBack()
        let pause = await frames(after: 2, on: next, expecting: 1)[0]
        await next.deliver(["id": pause["id"]!, "error": ["code": -32001, "message": "Not now"]])
        await eventually("refused") { session.outbox.first?.isFailed == true }
        XCTAssertEqual(session.words(for: session.outbox[0]), "Not changed. Not now Not saved on this device.")
        lockOutbox(false)
        try session.discard(session.outbox[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outboxURL.path), "saved again at the next change")
    }

    func testAnActionThatWentOnceGoesAgainUnchangedAfterADrop() async throws {
        await goAway()
        try await session.setPause(.at(now.addingTimeInterval(3600)))
        let next = try await comeBack()
        let first = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(first["params"]?["mute"], .number("3600"))
        await next.dropFromServer()
        await eventually("away again") { session.status != .signedIn }
        advance(60)

        socket = next
        let third = try await comeBack()
        let again = await frames(after: 2, on: third, expecting: 1)[0]
        XCTAssertEqual(again, first, "the same id with the same params, which the server does once (§1.2)")
    }

    func testAnEditOfAMessageDeletedMeanwhileAndARefusedJoinStayFailedAndTheRestGoesOn() async throws {
        let mine = try XCTUnwrap(session.store.message(LogID("201")!))
        await goAway()
        try await session.edit(MessageEdit(mine), text: "too late", mentions: [])
        try await session.join("closed")
        try await session.toggleReaction("🎉", on: LogID("200")!)

        let next = try await comeBack(meanwhile: [message("201", from: "ada", "", deleted: true).merging(logID: "203")])
        // Signed in can come before the frame that followed the auth result is applied.
        await eventually("the tombstone") { session.store.message(LogID("201")!)?.isTombstone == true }
        let join = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(join["method"], "room_join", "the edit of a deleted message never goes")
        await next.deliver(["id": join["id"]!, "error": ["code": -32001, "message": "That room is invite only"]])
        let react = await frames(after: 3, on: next, expecting: 1)[0]
        XCTAssertEqual(react["method"], "reactions", "the rest goes on")
        await answer(react, on: next)
        await eventually("drained") { !session.outbox.contains { $0.state == .sending } }

        XCTAssertEqual(session.outbox.map { session.words(for: $0) },
                       ["Not saved. That message was deleted.", "Not joined. That room is invite only"])
        XCTAssertEqual(session.queuedRoomActions("closed").count, 1, "the failure shows where it happened")
        try session.discard(session.outbox[0].id)
        XCTAssertEqual(session.outbox.count, 1)
    }

    func testARoomCreatedAwayWaitsAndIsMadeAtTheNextSignInButAPrivateOneNeedsTheConnection() async throws {
        await goAway()
        let made = try await session.createRoom(title: "Plans", description: "  ")
        XCTAssertNil(made, "no room yet to open")
        XCTAssertEqual(session.queuedRooms.map { session.words(for: $0) }, ["Creates room Plans once reconnected"])
        _ = try await session.createRoom(title: "Deploy", parentRoomID: "general")
        XCTAssertEqual(session.queuedRoomActions("general").map { session.words(for: $0) }, ["Creates thread Deploy once reconnected"])
        do {
            _ = try await session.createRoom(title: "Secret", isPrivate: true)
            XCTFail("a private room is checked once made, which needs the connection")
        } catch {}

        let next = try await comeBack()
        let first = await frames(after: 2, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([first]), [#"room_set title="Plans""#], "a blank description is left out")
        await answer(first, on: next, ["room_id": "plans"])
        let second = await frames(after: 3, on: next, expecting: 1)[0]
        XCTAssertEqual(requests([second]), [#"room_set parent_room_id="general" title="Deploy""#])
        await answer(second, on: next, ["room_id": "deploy"])
        await eventually("made") { session.outbox.isEmpty }
        XCTAssertEqual(session.queueSent, 2)
    }
}

private extension JSONValue {
    /// A message frame at a later `log_id`.
    func merging(logID: String) -> JSONValue {
        guard var params = self["params"]?.objectValue else { return self }
        params["log_id"] = .string(logID)
        return ["method": self["method"]!, "params": .object(params)]
    }
}
