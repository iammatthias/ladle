import Foundation

/// Someone else typing in a room (§4.6), shown until their `typing` seconds run out, a message
/// from them arrives there, or they send `typing: 0`.
public struct Typist: Hashable, Sendable {
    public var user: UserObject
    /// This showing of them, so a timer from an earlier one cannot end a refreshed one.
    let token: UUID
}

/// How typing is reported, as apron-web's client does it.
public struct TypingTimes: Hashable, Sendable {
    /// The `typing` seconds this client sends: others show you typing that long without a
    /// refresh (`TYPING_TIMEOUT_S`). A pause lets it run out rather than stop it.
    public var seconds: Int
    /// The least time between two `typing` frames for one room while typing goes on
    /// (`TYPING_REFRESH_MS`): well inside `seconds`, and far from one frame a keystroke.
    public var refresh: Duration
    /// The longest someone else shows as typing without a refresh, whatever they sent (`MAX_TYPING_S`).
    public var longest: Duration

    public init(seconds: Int = 15, refresh: Duration = .seconds(12), longest: Duration = .seconds(300)) {
        self.seconds = seconds
        self.refresh = refresh
        self.longest = longest
    }
}

extension ServerSession {
    /// The names of everyone else typing in `roomID`, in the order they last started or
    /// refreshed, as apron-web lists `typing`.
    public func typingNames(in roomID: String) -> [String] {
        (typing[roomID] ?? []).map { displayName(for: $0.user) }
    }

    /// The composer's text changed in `roomID`: with capability `activity`, says this user is
    /// typing (`typing: TypingTimes.seconds`), again only once `refresh` has passed, as apron-web's
    /// `composerInput` and `sendTyping`. A pause sends nothing: servers count every typing frame,
    /// stops included, so a stop and a fresh start for each pause would use up their limit on one
    /// long draft (apron-web #308). An emptied draft is no longer being written, so it stops.
    /// Nothing goes to a server without the capability, before sign-in, or from someone who may
    /// not write.
    public func composerChanged(_ text: String, in roomID: String) {
        onInput?()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if typingSentAt[roomID] != nil { Task { await stoppedTyping(in: roomID) } }
            return
        }
        // A live message shows itself as it is typed: no typing indicator besides.
        guard status == .signedIn, server?.has("activity") == true, mayWrite, liveMessage?.roomID != roomID else { return }
        let now = ContinuousClock.now
        // Typing somewhere else now: it ends where it was, rather than show there until it runs out (apron-web #209).
        let elsewhere = typingSentAt.keys.filter { $0 != roomID }.sorted(by: codePointLess).filter { forgetOwnTyping(in: $0) }
        let starts = typingSentAt[roomID].map { now - $0 >= environment.typing.refresh } ?? true
        if starts { typingSentAt[roomID] = now }
        if starts || !elsewhere.isEmpty {
            Task {
                for other in elsewhere { await notify("activity", ["room_id": .string(other), "typing": 0]) }
                if starts { await notify("activity", ["room_id": .string(roomID), "typing": .number(String(environment.typing.seconds))]) }
            }
        }
    }

    /// Ends this user's typing in `roomID` while it may still show there.
    func stoppedTyping(in roomID: String) async {
        guard forgetOwnTyping(in: roomID) else { return }
        await notify("activity", ["room_id": .string(roomID), "typing": 0])
    }

    /// Forgets that this user is typing in `roomID`; true if it may still show there. One that
    /// has run out needs no stop, which would only spend the server's typing limit.
    private func forgetOwnTyping(in roomID: String) -> Bool {
        guard let started = typingSentAt.removeValue(forKey: roomID) else { return false }
        return ContinuousClock.now - started < .seconds(environment.typing.seconds)
    }

    /// The composer is about to send `text` from `roomID`. A message ends this user's typing for
    /// everyone (§4.6), so the draft emptying for it sends no stop; a command does not end it.
    public func willSend(_ text: String, in roomID: String) {
        if !Draft(text: text, commands: server?.has("command") == true).isCommand { sentMessage(in: roomID) }
    }

    /// A message ends this user's typing for everyone (§4.6), so no `typing: 0` follows it.
    func sentMessage(in roomID: String) {
        typingSentAt[roomID] = nil
    }

    /// An `activity` broadcast's `typing` (§4.6) from someone else: seconds show or refresh them,
    /// at most `longest`, and `0` ends it. Absent or not a number of seconds, nothing changes.
    func applyTyping(_ params: JSONValue?) {
        guard let from = UserObject(params?["from"]), !isYou(from.userID), let roomID = OpaqueID.validated(params?["room_id"]),
              let seconds = params?["typing"]?.doubleValue, seconds.isFinite, seconds >= 0 else { return }
        endTyping(from.userID, in: roomID)
        guard seconds > 0 else { return }
        let typist = Typist(user: from, token: UUID())
        typing[roomID, default: []].append(typist)
        let wait = min(Duration.milliseconds(Int64(seconds * 1000)), environment.typing.longest)
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.expire(typist, in: roomID)
        }
    }

    /// A new message from `userID` in `roomID` ends their typing there (§4.6).
    func endTyping(_ userID: String, in roomID: String) {
        guard let typists = typing[roomID], typists.contains(where: { $0.user.userID == userID }) else { return }
        let rest = typists.filter { $0.user.userID != userID }
        typing[roomID] = rest.isEmpty ? nil : rest
    }

    /// Forgets all typing, both ways, when the connection ends: the next one starts afresh.
    func clearTyping() {
        typing = [:]
        typingSentAt = [:]
    }

    private func expire(_ typist: Typist, in roomID: String) {
        guard typing[roomID]?.contains(typist) == true else { return }
        endTyping(typist.user.userID, in: roomID)
    }
}

/// What says who is typing, as apron-web's TypingIndicator (above the composer, wide) and
/// RoomHeader (the subtitle, on a phone). Each name is isolated in its own direction.
public enum TypingLine {
    /// "Ada is typing…", "Ada and Bram are typing…", then "Several people are typing…".
    public static func line(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "\(TextDirection.isolated(names[0])) is typing…"
        case 2: "\(TextDirection.isolated(names[0])) and \(TextDirection.isolated(names[1])) are typing…"
        default: "Several people are typing…"
        }
    }

    /// "Ada is typing…", then "3 people are typing…".
    public static func subtitle(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "\(TextDirection.isolated(names[0])) is typing…"
        default: "\(names.count) people are typing…"
        }
    }
}
