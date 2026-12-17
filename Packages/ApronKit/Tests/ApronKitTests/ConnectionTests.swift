import Synchronization
import XCTest
@testable import ApronKit

/// With `LADLE_FRAME_LOG` set, every frame a client sends through `FakeTransport` is appended to
/// that file, one per line, for `scripts/check-frames.sh` to validate against the spec's schema.
enum FrameLog {
    private static let file = Mutex<FileHandle?>({
        guard let path = ProcessInfo.processInfo.environment["LADLE_FRAME_LOG"] else { return nil }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
        return handle
    }())

    static func append(_ frame: String) {
        file.withLock { $0?.write(Data((frame.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)) }
    }
}

/// An in-memory transport: the test plays the server, feeding frames in and reading frames out.
actor FakeTransport: FrameTransport {
    private var inbox: [String] = []
    private var inboxClosed = false
    private var reader: CheckedContinuation<String?, Never>?
    nonisolated let sent: AsyncStream<String>
    private let sentSink: AsyncStream<String>.Continuation
    private(set) var connectCalls = 0
    private(set) var closed = false
    /// Every frame the client sent, in order.
    private(set) var sentLog: [String] = []

    /// `dropped` starts the transport already closed by the server, so connecting fails.
    private let rejection: Int?

    /// `rejectedWith` fails the upgrade with that HTTP status.
    init(dropped: Bool = false, rejectedWith rejection: Int? = nil) {
        self.rejection = rejection
        (sent, sentSink) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        inboxClosed = dropped
    }

    func connect() async throws { connectCalls += 1 }

    func send(_ text: String) async throws {
        if closed { throw FrameTransportError.closed }
        sentLog.append(text)
        sentSink.yield(text)
        FrameLog.append(text)
    }

    func receive() async throws -> String {
        if let rejection { throw FrameTransportError.handshakeRejected(status: rejection) }
        if !inbox.isEmpty { return inbox.removeFirst() }
        if inboxClosed { throw closedError }
        let next = await withCheckedContinuation { reader = $0 }
        guard let next else { throw closedError }
        return next
    }

    private var closeFrame: CloseFrame?
    private var closedError: FrameTransportError { closeFrame.map(FrameTransportError.closedByServer) ?? .closed }

    func close() async {
        closed = true
        dropFromServer()
    }

    /// The server sends a frame.
    func deliver(_ frame: JSONValue) { deliver(raw: frame.serialized()) }

    func deliver(raw text: String) {
        if let reader { self.reader = nil; reader.resume(returning: text) } else { inbox.append(text) }
    }

    /// The server closes the socket with a close frame.
    func close(code: Int, reason: String) {
        closeFrame = CloseFrame(code: code, reason: reason)
        dropFromServer()
    }

    /// The server closes the socket.
    func dropFromServer() {
        inboxClosed = true
        reader?.resume(returning: nil)
        reader = nil
    }
}

final class ConnectionTests: XCTestCase {
    private let greeting: JSONValue = ["method": "server", "params": ["apron": 11, "auth": ["guest", "token"], "capabilities": ["rooms", "history"], "welcome": "Hi"]]

    private func makeConnection() -> (Connection, FakeTransport) {
        let transport = FakeTransport()
        let counter = Mutex(0)
        let connection = Connection(transport: transport, makeRequestID: {
            counter.withLock { $0 += 1; return "c\($0)" }
        })
        return (connection, transport)
    }

    func testConnectReturnsTheTypedServerFrame() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        let server = try await connection.connect()
        XCTAssertEqual(server.apron, 11)
        XCTAssertEqual(server.auth, ["guest", "token"])
        XCTAssertEqual(server.capabilities, ["rooms", "history"])
        XCTAssertEqual(server.welcome, "Hi")
        XCTAssertNil(server.ping)
        let kept = await connection.server
        XCTAssertEqual(kept, server)
        let pingInterval = await connection.pingInterval
        XCTAssertNil(pingInterval)
        let calls = await transport.connectCalls
        XCTAssertEqual(calls, 1)
    }

    func testRequestSendsTheExactFrameAndMatchesTheReplyByID() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()

        let auth = Task { try await connection.request("auth", params: ["scheme": "guest", "name": "Ada"]) }
        let sentText = await outgoing.next()
        XCTAssertEqual(sentText, #"{"id":"c1","method":"auth","params":{"name":"Ada","scheme":"guest"}}"#)

        await transport.deliver(["id": "unrelated", "result": ["ignored": true]])
        await transport.deliver(["id": "c1", "result": ["you": ["user_id": "guest_7", "name": "Ada"]], "jsonrpc": "2.0"])
        let result = try await auth.value
        XCTAssertEqual(result, ["you": ["user_id": "guest_7", "name": "Ada"]])

        let message = Task { try await connection.request("message", params: ["body": ["text": "hi"]]) }
        let second = await outgoing.next()
        XCTAssertEqual(second, #"{"id":"c2","method":"message","params":{"body":{"text":"hi"}}}"#)
        await transport.deliver(["id": "c2", "result": ["message_id": "1724803200042"]])
        let posted = try await message.value
        XCTAssertEqual(posted["message_id"], "1724803200042")
    }

    func testPipelinedRequestsReachTheWireInCallOrderAndRepliesResolveOutOfOrder() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()
        let auth = try await connection.send("auth", params: ["scheme": "guest"])
        let rooms = try await connection.send("room_list", params: ["filter": "joined"])
        let history = try await connection.send("history", params: ["room_id": "general"])
        var sent: [String] = []
        for _ in 0 ..< 3 { sent.append(await outgoing.next() ?? "") }
        XCTAssertEqual(sent, [
            #"{"id":"c1","method":"auth","params":{"scheme":"guest"}}"#,
            #"{"id":"c2","method":"room_list","params":{"filter":"joined"}}"#,
            #"{"id":"c3","method":"history","params":{"room_id":"general"}}"#,
        ])
        await transport.deliver(["id": "c3", "result": ["messages": []]])
        await transport.deliver(["id": "c1", "result": ["you": ["user_id": "guest_1"]]])
        let roomsValue = Task { try await rooms.value }
        await transport.deliver(["id": "c2", "error": ["code": -32001, "message": "Denied"]])
        let historyResult = try await history.value
        let authResult = try await auth.value
        XCTAssertEqual(historyResult, ["messages": []])
        XCTAssertEqual(authResult, ["you": ["user_id": "guest_1"]])
        do {
            _ = try await roomsValue.value
            XCTFail("expected denied")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.Code.denied)
        }
        await connection.close()
    }

    func testAnUnansweredRequestTimesOutAndARetryKeepsItsID() async throws {
        let transport = FakeTransport()
        let connection = Connection(transport: transport, makeRequestID: { "c1" }, requestTimeout: .milliseconds(50))
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()
        do {
            _ = try await connection.request("message", params: ["room_id": "general"])
            XCTFail("expected a timeout")
        } catch let error as Connection.Failure {
            XCTAssertEqual(error, .timedOut)
        }
        let retry = Task { try await connection.request("message", params: ["room_id": "general"], id: "c1") }
        _ = await outgoing.next()
        let resent = await outgoing.next()
        XCTAssertEqual(resent, #"{"id":"c1","method":"message","params":{"room_id":"general"}}"#)
        await transport.deliver(["id": "c1", "result": ["message_id": "7"]])
        let result = try await retry.value
        XCTAssertEqual(result, ["message_id": "7"])
    }

    func testErrorReplyThrowsTheRPCError() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()
        let pending = Task { try await connection.request("room_join", params: ["room_id": "secret"]) }
        _ = await outgoing.next()
        await transport.deliver(["id": "c1", "error": ["code": -32001, "message": "Denied", "data": ["reason": "private"]]])
        do {
            _ = try await pending.value
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error, RPCError(code: RPCError.Code.denied, message: "Denied", data: ["reason": "private"]))
        }
    }

    func testNotificationsStreamInOrderAndServerFramesReplace() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        await transport.deliver(["method": "message", "params": ["message_id": "100", "log_id": "100", "room_id": "general", "from": ["user_id": "alice"], "body": ["text": "hi"]]])
        await transport.deliver(raw: "not json at all")
        await transport.deliver(["method": "server", "params": ["apron": 11, "auth": ["token"], "ping": 30]])
        await transport.deliver(["method": "activity", "params": ["room_id": "general", "typing": 8]])

        var received: [WireNotification] = []
        for await notification in connection.notifications {
            received.append(notification)
            if received.count == 4 { break }
        }
        XCTAssertEqual(received.map(\.method), ["server", "message", "server", "activity"])
        XCTAssertEqual(received[3].params, ["room_id": "general", "typing": 8])
        let server = await connection.server
        XCTAssertEqual(server?.auth, ["token"])
        XCTAssertEqual(server?.ping, 30)
        let pingInterval = await connection.pingInterval
        XCTAssertEqual(pingInterval, .seconds(30))
        await connection.close()
    }

    func testPingsAtTheServersInterval() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(["method": "server", "params": ["apron": 11, "auth": ["guest"], "ping": 0.02]])
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()
        let first = await outgoing.next()
        await transport.deliver(raw: #"{"method":"pong"}"#)
        let second = await outgoing.next()
        XCTAssertEqual([first, second], [#"{"method":"ping"}"#, #"{"method":"ping"}"#])
        await connection.close()
    }

    func testASilentConnectionClosesAfterTwoPingIntervals() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(["method": "server", "params": ["apron": 11, "auth": ["guest"], "ping": 0.05]])
        _ = try await connection.connect()
        var ended = false
        for await _ in connection.notifications {}
        ended = true
        XCTAssertTrue(ended)
        let closed = await transport.closed
        XCTAssertTrue(closed, "the socket is closed, so the session reconnects")
    }

    func testPongsKeepAConnectionOpen() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(["method": "server", "params": ["apron": 11, "auth": ["guest"], "ping": 0.05]])
        _ = try await connection.connect()
        let answering = Task {
            for await frame in transport.sent where frame == #"{"method":"ping"}"# {
                await transport.deliver(raw: #"{"method":"pong"}"#)
            }
        }
        try await Task.sleep(for: .milliseconds(400))
        let closed = await transport.closed
        XCTAssertFalse(closed)
        answering.cancel()
        await connection.close()
    }

    func testAtMostSevenRequestsWaitForRepliesAtOnce() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var replies: [Connection.Reply] = []
        for _ in 1 ... 9 { replies.append(try await connection.send("me")) }
        var outgoing = transport.sent.makeAsyncIterator()
        for _ in 1 ... 7 { _ = await outgoing.next() }
        try await Task.sleep(for: .milliseconds(50))
        let sentBeforeAReply = await transport.sentLog.count
        XCTAssertEqual(sentBeforeAReply, 7)
        await transport.deliver(["id": "c1", "result": [:]])
        let eighth = await outgoing.next()
        XCTAssertEqual(eighth, #"{"id":"c8","method":"me"}"#)
        _ = try await replies[0].value
        await connection.close()
    }

    func testASecondHistoryWaitsForTheFirstAndTheRequestsBehindItKeepTheirOrder() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        _ = try await connection.send("history", params: ["room_id": "a"])
        _ = try await connection.send("history", params: ["room_id": "b"])
        _ = try await connection.send("me")
        var outgoing = transport.sent.makeAsyncIterator()
        let first = await outgoing.next()
        try await Task.sleep(for: .milliseconds(50))
        let sentBeforeAReply = await transport.sentLog
        XCTAssertEqual(sentBeforeAReply, [first].compactMap { $0 })
        XCTAssertEqual(first, #"{"id":"c1","method":"history","params":{"room_id":"a"}}"#)
        await transport.deliver(["id": "c1", "result": [:]])
        let second = await outgoing.next()
        let third = await outgoing.next()
        XCTAssertEqual([second, third], [#"{"id":"c2","method":"history","params":{"room_id":"b"}}"#, #"{"id":"c3","method":"me"}"#])
        await connection.close()
    }

    func testAFrameOver256KiBFailsWithoutBeingSent() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        do {
            _ = try await connection.request("message", params: ["body": ["text": .string(String(repeating: "é", count: 131_100))]])
            XCTFail("a frame over 256 KiB is refused")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.Code.tooLarge)
        }
        do {
            _ = try await connection.request("me", id: String(repeating: "x", count: 129))
            XCTFail("an id over 128 bytes is refused")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.Code.tooLarge)
        }
        _ = try await connection.send("me")
        var outgoing = transport.sent.makeAsyncIterator()
        let first = await outgoing.next()
        XCTAssertEqual(first, #"{"id":"c2","method":"me"}"#, "nothing refused reached the wire")
        await connection.close()
    }

    func testA32KiBFrameWith16KiBOfTextGoesOutAndComesInWhole() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        // 16 KiB of text that JSON escapes to twice its size: the demo's largest message, in its largest frame.
        let text = String(repeating: "\"\\", count: 8_192)
        XCTAssertEqual(text.utf8.count, 16_384)
        _ = try await connection.send("message", params: ["room_id": "general", "body": ["text": .string(text)]])
        var outgoing = transport.sent.makeAsyncIterator()
        let next = await outgoing.next()
        let sent = try XCTUnwrap(next)
        XCTAssertEqual(sent.utf8.count, 32_848, "a frame past 16 KiB is sent")
        await transport.deliver(["method": "message", "params": ["message_id": "100", "log_id": "100", "room_id": "general",
                                                                 "from": ["user_id": "alice"], "body": ["text": .string(text)]]])
        var received: WireNotification?
        for await notification in connection.notifications where notification.method == "message" {
            received = notification
            break
        }
        XCTAssertEqual(received?.params?["body"]?["text"]?.stringValue, text, "the whole text, to the byte")
        await connection.close()
    }

    func testServerCloseFailsPendingRequestsAndFinishesTheStream() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(greeting)
        _ = try await connection.connect()
        var outgoing = transport.sent.makeAsyncIterator()
        let pending = Task { try await connection.request("me") }
        _ = await outgoing.next()
        await transport.dropFromServer()
        do {
            _ = try await pending.value
            XCTFail("expected a failure")
        } catch let error as Connection.Failure {
            XCTAssertEqual(error, .closed)
        }
        var remaining: [WireNotification] = []
        for await notification in connection.notifications { remaining.append(notification) }
        XCTAssertEqual(remaining.map(\.method), ["server"])
        do {
            _ = try await connection.request("me")
            XCTFail("a closed connection rejects requests")
        } catch let error as Connection.Failure {
            XCTAssertEqual(error, .closed)
        }
    }

    func testAnInvalidFirstFrameFailsConnect() async throws {
        let (connection, transport) = makeConnection()
        await transport.deliver(["method": "server", "params": ["auth": ["guest"]]])
        do {
            _ = try await connection.connect()
            XCTFail("expected invalidServerFrame")
        } catch let error as Connection.Failure {
            XCTAssertEqual(error, .invalidServerFrame)
        }
    }
}
