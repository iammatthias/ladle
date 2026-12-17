import XCTest

/// Ladle against the public demo server, driven through its UI: add the official server as a
/// guest, read `general`, and reach the sign-in form. Needs the network, so it runs only from the
/// `LadleLiveSmoke` scheme (`./build.sh smoke`), never with the hermetic tests. It starts from a fresh
/// install: `./build.sh smoke` removes the app from the simulator first.
@MainActor
final class LiveSmokeTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAGuestReadsTheDemoAndReachesSignIn() throws {
        shot("1-servers")
        app.buttons["Add Server"].firstMatch.tap()
        let demo = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Apron Demo'")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 10), "the official server row")
        demo.tap()
        shot("2-add-server")
        app.navigationBars.buttons["Connect"].tap()

        let general = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'general'")).firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 30), "the room list shows general")
        shot("3-rooms")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'newer than this version of Ladle'")).firstMatch.exists,
                       "no version warning")
        general.tap()

        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'welcome' OR label CONTAINS[c] 'apron'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 30), "general shows messages")
        shot("4-general")

        let signIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign In'")).firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 10), "a guest is offered Sign In")
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Sign In"].waitForExistence(timeout: 10), "the sign-in form opens")
        shot("5-sign-in")
    }
}
