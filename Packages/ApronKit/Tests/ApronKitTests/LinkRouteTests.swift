import XCTest
@testable import ApronKit

final class LinkRouteTests: XCTestCase {
    private let home = ServerRecord(id: UUID(uuidString: "6C61646C-0000-4000-8000-000000000001")!, url: URL(string: "wss://home.example/ws")!,
                                    account: ServerRecord.Account(userID: "sam", name: "Sam", scheme: "token"))
    /// A second account on home: a bot saved as its own record at the same URL.
    private let bot = ServerRecord(id: UUID(uuidString: "6C61646C-0000-4000-8000-000000000002")!, url: URL(string: "wss://home.example/ws")!,
                                   account: ServerRecord.Account(userID: "sous", name: "Sous Chef", scheme: "token"))

    private func link(_ text: String) throws -> ApronLink { try XCTUnwrap(ApronLink(URL(string: text)!)) }

    func testALinkToASavedServersPlaceOpensIt() throws {
        let place = try link("https://link.apron.chat/#server=wss://home.example/ws&room=general&message=1793091900000")
        XCTAssertEqual(LinkRoute(place, records: [home]), .place(home.id, place))
    }

    func testASignInLinkForASavedServerOpensItsSignInSheet() throws {
        let signIn = try link("https://link.apron.chat/#server=wss://home.example/ws&token=inv_Qm7x")
        XCTAssertEqual(LinkRoute(signIn, records: [home]),
                       .signIn(home, TokenPayload(token: "inv_Qm7x", server: URL(string: "wss://home.example/ws"))))
    }

    func testALinkToAnotherServerOffersToAddIt() throws {
        let other = try link("https://link.apron.chat/#server=wss://chat.example/ws&room=general")
        XCTAssertEqual(LinkRoute(other, records: [home]), .addServer(TokenPayload(token: "", server: URL(string: "wss://chat.example/ws")), place: other))
    }

    func testTheDemosLinkToARoomUnderAPathOffersToAddThatServer() throws {
        let piper = try link("https://link.apron.chat/#server=wss://scene.apron.chat/piper&room=eng")
        XCTAssertEqual(piper.server, URL(string: "wss://scene.apron.chat/piper"))
        XCTAssertEqual(piper.room, "eng")
        let server = URL(string: "wss://scene.apron.chat/piper")
        XCTAssertEqual(LinkRoute(piper, records: [home]), .addServer(TokenPayload(token: "", server: server), place: piper))
        let scene = ServerRecord(url: URL(string: "wss://scene.apron.chat/")!)
        XCTAssertEqual(LinkRoute(piper, records: [scene]), .addServer(TokenPayload(token: "", server: server), place: piper),
                       "another server on the same host is not it")
        let saved = ServerRecord(url: URL(string: "wss://scene.apron.chat/piper")!)
        XCTAssertEqual(LinkRoute(piper, records: [saved, scene]), .place(saved.id, piper))
        XCTAssertEqual(saved.label, "scene.apron.chat/piper", "a new record is named by host and path")
        XCTAssertEqual(saved.origin, "https://scene.apron.chat")
    }

    func testAServerIsNamedByItsHostAndPath() {
        XCTAssertEqual(URL(string: "wss://scene.apron.chat/piper")!.serverLabel, "scene.apron.chat/piper")
        XCTAssertEqual(URL(string: "wss://scene.apron.chat/piper/")!.serverLabel, "scene.apron.chat/piper")
        XCTAssertEqual(URL(string: "wss://server.apron.chat/")!.serverLabel, "server.apron.chat")
        XCTAssertEqual(URL(string: "ws://localhost:8080/ws")!.serverLabel, "localhost:8080/ws")
        XCTAssertEqual(URL(string: "apron:?room=x")!.serverLabel, "")
    }

    func testARelativeLinkGoesNowhere() throws {
        XCTAssertNil(LinkRoute(try link("apron:?room=general"), records: [home]))
    }

    func testAPlaceLinkOnAServerWithTwoAccountsGoesToTheOneThatSeesIt() throws {
        let place = try link("https://link.apron.chat/#server=wss://home.example/ws&room=ops&message=1793091900000")
        XCTAssertEqual(LinkRoute(place, records: [home, bot], sees: { $0 == bot.id }), .place(bot.id, place))
        XCTAssertEqual(LinkRoute(place, records: [home, bot], preferred: home.id, sees: { $0 == bot.id }), .place(bot.id, place),
                       "the account that can see the place comes before the open one")
    }

    func testAPlaceLinkBothAccountsSeeGoesToTheOpenOneElseAsks() throws {
        let place = try link("https://link.apron.chat/#server=wss://home.example/ws&room=general")
        XCTAssertEqual(LinkRoute(place, records: [home, bot], preferred: bot.id), .place(bot.id, place))
        XCTAssertEqual(LinkRoute(place, records: [home, bot], preferred: nil),
                       .chooseAccount(AccountChoice(link: place, token: nil, accounts: [home, bot])))
        let other = UUID(uuidString: "6C61646C-0000-4000-8000-000000000009")!
        XCTAssertEqual(LinkRoute(place, records: [home, bot], preferred: other),
                       .chooseAccount(AccountChoice(link: place, token: nil, accounts: [home, bot])), "another server open is no tiebreak")
        XCTAssertEqual(LinkRoute(place, records: [home, bot], preferred: nil, sees: { _ in false }),
                       .chooseAccount(AccountChoice(link: place, token: nil, accounts: [home, bot])), "no account sees it yet: all are offered")
    }

    func testASignInLinkOnAServerWithTwoAccountsAlwaysAsks() throws {
        let signIn = try link("https://link.apron.chat/#server=wss://home.example/ws&token=inv_Qm7x")
        let choice = AccountChoice(link: signIn, token: "inv_Qm7x", accounts: [home, bot])
        XCTAssertEqual(LinkRoute(signIn, records: [home, bot], preferred: home.id), .chooseAccount(choice))
        XCTAssertEqual(choice.title, "Sign in to home.example/ws as…")
        XCTAssertEqual(choice.accounts.map(\.accountLabel), ["Sam", "Sous Chef"])
        XCTAssertEqual(choice.newAccount, TokenPayload(token: "inv_Qm7x", server: URL(string: "wss://home.example/ws")))
        XCTAssertEqual(AccountChoice.newAccountLabel, "Sign In as a New Account")
        XCTAssertEqual(choice.route(bot.id), .signIn(bot, TokenPayload(token: "inv_Qm7x", server: URL(string: "wss://home.example/ws"))))
        XCTAssertNil(choice.route(UUID()))
    }

    func testAPlaceChoiceWordsAndRoutes() throws {
        let place = try link("https://link.apron.chat/#server=wss://home.example/ws&room=general")
        var guest = bot
        guest.account = ServerRecord.Account(userID: "~g7", name: "Guest 7", scheme: "guest")
        var fresh = bot
        fresh.account = nil
        let choice = AccountChoice(link: place, token: nil, accounts: [home, guest, fresh])
        XCTAssertEqual(choice.title, "Open on home.example/ws as…")
        XCTAssertEqual(choice.accounts.map(\.accountLabel), ["Sam", "Guest 7 (guest)", "Not signed in"])
        XCTAssertNil(choice.newAccount)
        XCTAssertEqual(choice.route(home.id), .place(home.id, place))
    }

    @MainActor
    func testALinkWithOurStateContinuesOnlyFromTheServerItWentTo() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let proposals = Proposals()
        let own = Proposal(scheme: .email, kind: .signIn, server: home.id, state: "q8Rz", expires: now.addingTimeInterval(60))
        proposals.remember(own, now: now)
        let back = try link("https://link.apron.chat/#server=wss://home.example/ws&token=Hk41&state=q8Rz")
        XCTAssertEqual(LinkRoute(back, records: [home], proposal: proposals.find(back.state, now: now)), .proposal(own, token: "Hk41"))
        let elsewhere = try link("https://link.apron.chat/#server=wss://elsewhere.example/ws&token=Hk41&state=q8Rz")
        XCTAssertEqual(LinkRoute(elsewhere, records: [home], proposal: proposals.find(elsewhere.state, now: now)),
                       .dropped("Ladle didn’t use this sign-in link: it came from another server than the one you asked to sign in to."))
        XCTAssertEqual(LinkRoute(back, records: [], proposal: own), .dropped(LinkRoute.otherServerWords), "its server is no longer saved")
        let foreign = try link("https://link.apron.chat/#server=wss://home.example/ws&token=Hk41&state=zzz")
        XCTAssertEqual(LinkRoute(foreign, records: [home], proposal: nil), .signIn(home, TokenPayload(token: "Hk41", server: home.url)),
                       "another device's state asks first")
    }

    func testAnAccountWithoutANameIsItsUserID() {
        var record = home
        record.account = ServerRecord.Account(userID: "sam", scheme: "email")
        XCTAssertEqual(record.accountLabel, "@sam")
    }
}
