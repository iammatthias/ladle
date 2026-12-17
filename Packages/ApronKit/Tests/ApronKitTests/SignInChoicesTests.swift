import XCTest
@testable import ApronKit

/// apron-web's `parseLabels`, `schemeName`, `externalOptions` and `expandExternal` vectors.
final class SignInChoicesTests: XCTestCase {
    private func server(_ params: JSONValue) throws -> ServerInfo {
        var object = params.objectValue ?? [:]
        object["apron"] = 11
        if object["auth"] == nil { object["auth"] = ["token"] }
        return try XCTUnwrap(ServerInfo(params: .object(object)))
    }

    func testLabelsAreStringsOnOneLineCutTo64Characters() throws {
        XCTAssertEqual(try server(["labels": ["external": "Acme SSO", "token": "Invite code", "ext:smartcard": "Smartcard", "email": 3, "guest": nil, "webauthn": ["Passkey"]]]).labels,
                       ["external": "Acme SSO", "token": "Invite code", "ext:smartcard": "Smartcard"])
        for value: JSONValue in [nil, "Acme SSO", ["Acme SSO"], 64, [:], ["external": 1], ["external": "   "]] {
            XCTAssertEqual(try server(["labels": value]).labels, [:])
        }
        XCTAssertEqual(try server(["labels": ["external": "  Acme\n\tSSO \r\n"]]).labels, ["external": "Acme SSO"])
        XCTAssertEqual(try server(["labels": ["external": "Acme\u{202E} OSS\u{07}"]]).labels, ["external": "Acme OSS"])
        XCTAssertEqual(try server(["labels": ["external": "<b>Acme</b> *SSO*"]]).labels, ["external": "<b>Acme</b> *SSO*"], "plain text, never markup")
        let at = String(repeating: "a", count: 64)
        XCTAssertEqual(try server(["labels": ["external": .string(at + "b")]]).labels["external"], at)
        XCTAssertEqual(try server(["labels": ["external": .string(String(repeating: "a", count: 63) + "🔑🔑")]]).labels["external"],
                       String(repeating: "a", count: 63) + "🔑", "an emoji counts as one")
    }

    func testEachSchemeGoesByTheServersLabelElseLadlesName() {
        let labels = ["external": "Acme SSO", "token": "Invite code"]
        XCTAssertEqual(ConnectForm.name(of: .external, labels: labels, host: "chat.example"), "Acme SSO")
        XCTAssertEqual(ConnectForm.name(of: .token, labels: labels, host: nil), "Invite code")
        XCTAssertEqual(ConnectForm.name(of: .passkey, labels: labels, host: nil), "Passkey")
        XCTAssertEqual(ConnectForm.name(of: .guest, labels: [:], host: nil), "Guest")
        XCTAssertEqual(ConnectForm.name(of: .external, labels: [:], host: "chat.example"), "chat.example")
        XCTAssertEqual(ConnectForm.name(of: .external, labels: [:], host: ""), "External sign-in")
    }

    private let options: JSONValue = [["id": "passkey", "label": "Passkey"], ["id": "ethereum", "label": "Ethereum"], ["id": "bluesky", "label": "Bluesky"]]

    func testTheWaysAreReadOnlyWhereTheServerAdvertisesTwoOrMore() throws {
        let three = [ExternalOption(id: "passkey", label: "Passkey"), ExternalOption(id: "ethereum", label: "Ethereum"), ExternalOption(id: "bluesky", label: "Bluesky")]
        XCTAssertEqual(try server(["capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": options]]]).externalOptions, three)
        XCTAssertNil(try server(["capabilities": [], "ext": ["auth_external": ["options": options]]]).externalOptions)
        XCTAssertNil(try server(["capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": [["id": "passkey", "label": "Passkey"]]]]]).externalOptions)
        let many = JSONValue.array((0 ..< 40).map { ["id": .string("w\($0)"), "label": .string("Way \($0)")] })
        XCTAssertEqual(try server(["capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": many]]]).externalOptions?.map(\.id),
                       (0 ..< 16).map { "w\($0)" })
        XCTAssertNil(try server(["capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": "nope"]]]).externalOptions)
    }

    func testWellFormedWaysAreKeptTheFirstOfARepeatedID() throws {
        let listed: JSONValue = [
            ["id": "a", "label": "  Ethereum\n wallet "], ["id": "a", "label": "Again"], ["id": "", "label": "Empty"],
            ["id": .string(String(repeating: "x", count: 65)), "label": "Long"], ["id": "b"], ["id": 7, "label": "Number"], nil,
            ["id": "c", "label": "Bluesky"],
        ]
        XCTAssertEqual(try server(["capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": listed]]]).externalOptions,
                       [ExternalOption(id: "a", label: "Ethereum wallet"), ExternalOption(id: "c", label: "Bluesky")])
    }

    func testEachWayStandsInForExternalLeavingOutOneNamedAsAnotherChoiceIs() throws {
        let offered = try server(["auth": ["webauthn", "external", "guest"], "capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": options]]])
        XCTAssertEqual(ConnectForm.choices(offered: offered, host: "chat.example"), [
            SignInChoice(method: .passkey, label: "Passkey"),
            SignInChoice(method: .external, externalOption: "ethereum", label: "Ethereum"),
            SignInChoice(method: .external, externalOption: "bluesky", label: "Bluesky"),
            SignInChoice(method: .guest, label: "Guest"),
        ])
        let noPasskeys = try server(["auth": ["external", "guest"], "capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": options]]])
        XCTAssertEqual(ConnectForm.choices(offered: noPasskeys, host: "chat.example").map(\.id), ["external:passkey", "external:ethereum", "external:bluesky", "guest"])
        let noExternal = try server(["auth": ["webauthn", "guest"], "capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": options]]])
        XCTAssertEqual(ConnectForm.choices(offered: noExternal, host: nil).map(\.id), ["webauthn", "guest"])
        let labelled = try server(["auth": ["webauthn", "external"], "labels": ["external": "Acme SSO"]])
        XCTAssertEqual(ConnectForm.choices(offered: labelled, host: "chat.example").map(\.label), ["Passkey", "Acme SSO"])
    }

    func testTheFormPicksAWayAndTheStackedPickerMarksItExternal() throws {
        let offered = try server(["auth": ["external", "token"], "capabilities": ["ext:auth_external"], "ext": ["auth_external": ["options": options]]])
        let choices = ConnectForm.choices(offered: offered, host: "chat.example")
        var form = ConnectForm(record: nil, mayWrite: true, prefill: nil)
        form.choose(choices[1])
        XCTAssertEqual(form.method, .external)
        XCTAssertEqual(form.externalOption, "ethereum")
        XCTAssertEqual(form.choice(in: choices), choices[1])
        form.externalOption = "gone"
        XCTAssertEqual(form.choice(in: choices), choices[0], "a way no longer offered falls back to the first")
        XCTAssertEqual(choices.map(\.markedExternal), [true, true, true, false])
        XCTAssertFalse(SignInChoice(method: .external, externalOption: "sso", label: "External login").markedExternal, "its name says so")
        XCTAssertTrue(SignInChoice(method: .external, externalOption: "x", label: "Externally Hosted").markedExternal)
    }
}
