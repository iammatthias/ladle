import Foundation

/// A link in a message's or notice's menu: Open opens `url`, Copy Link and Share give `shared`,
/// its web form (`ApronLink.outbound`), under the link's host.
public struct MenuLink: Hashable, Sendable {
    public var url: URL
    public var shared: URL
    public var title: String
}

/// What a message's menu offers, as the session allows it: reactions, Reply, Copy Link, Copy
/// Text, Select Text, Start Thread, Move To, the body's first three links, and Edit and Delete.
public struct MessageMenu: Sendable {
    /// The quick reactions and More Reactions: signed in, or away to sign back in (they queue), on
    /// a server with `reactions`.
    public var reacts: Bool
    /// Reply and the reactions are off, with the reason, for a user who may not write.
    public var mayWrite: Bool
    /// Copy Text's text, as written (`body.text`, a markdown message's Markdown); nil for a
    /// deleted message or one without text, as apron-web offers it (#305).
    public var text: String?
    /// Select Text's text, as read (`MessageText.plain`); nil for a message without text.
    public var selectableText: String?
    /// Copy Link's web link to the message.
    public var link: URL?
    /// Start Thread: in a room, not a thread (threads don't nest), on a server with `rooms`.
    /// Off with the reason, as Reply, for a user who may not write.
    public var startsThread: Bool
    /// Move To's rooms, by id: none unless the user may move the message.
    public var moveDestinations: [String]
    public var links: [MenuLink]
    /// Edit and Delete: the user's own message, signed in or queued while away, may write, on a
    /// server with `edit`.
    public var editable: Bool
    /// Remove Reply Reference: an editable message that replies, as apron-web offers it.
    public var removesReply: Bool

    @MainActor
    public init(_ message: MessageSnapshot, in session: ServerSession) {
        reacts = session.acts && session.offers("reactions")
        mayWrite = session.mayWrite
        text = message.isTombstone || message.plainText.isEmpty ? nil : message.plainText
        selectableText = message.plainText.isEmpty ? nil : MessageText.plain(message.body)
        link = ApronLink(server: session.record.url, room: message.roomID, message: message.messageID).webURL
        startsThread = session.status == .signedIn && session.server?.has("rooms") == true && !message.isTombstone
            && session.store.room(message.roomID).map { $0.parentRoomID == nil } ?? false
        moveDestinations = session.mayMove(message) ? session.moveDestinations(for: message) : []
        links = MenuLink.links(in: message.body, from: session.record.url)
        editable = session.acts && session.mayWrite && session.isYou(message.from.userID) && session.offers("edit")
        removesReply = editable && message.replyTo != nil
    }
}

/// What a notice's menu offers: a message's without reactions, replies or edits, and each of
/// its first three code spans to copy on its own (a token, a command), as apron-web's copy
/// buttons on a notice's code. `title` is the line over the notice.
public struct NoticeMenu: Sendable {
    public var title: String?
    /// Copy Text's and Select Text's text, as read.
    public var text: String
    public var code: [String]
    public var links: [MenuLink]
    /// The sign-in links (Appendix A.4: `server` and `token`, which only servers write) a
    /// `~private` notice holds, as the server wrote them, each offered as a QR code for another
    /// device to scan, as apron-web's `offerSignInQr`.
    public var signInLinks: [URL]

    @MainActor
    public init(_ notice: Notice, in session: ServerSession) {
        switch notice.from.userID {
        case "~private": title = "Only you can see this"
        case "~room": title = nil
        case "~server": title = session.serverName
        default: title = session.displayName(for: notice.from)
        }
        text = MessageText.plain(notice.body)
        code = Array(MessageText.code(notice.body).prefix(3))
        links = MenuLink.links(in: notice.body, from: session.record.url)
        signInLinks = notice.from.userID == "~private" ? MessageText.links(notice.body).filter { ApronLink($0)?.token != nil } : []
    }
}

extension MenuLink {
    /// The first three links in a body.
    static func links(in body: JSONValue?, from server: URL) -> [MenuLink] {
        MessageText.links(body).prefix(3).map { url in
            MenuLink(url: url, shared: ApronLink.outbound(url, from: server), title: url.host() ?? url.absoluteString)
        }
    }
}
