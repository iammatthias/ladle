import XCTest
@testable import ApronKit

@MainActor
final class RemindersTests: XCTestCase {
    private let server = UUID(uuidString: "6C61646C-0000-4000-8000-000000000001")!
    private var key: ReminderKey { ReminderKey(server: server, roomID: "general", messageID: LogID("1793091900000")!) }

    private func reminder(at seconds: TimeInterval, _ key: ReminderKey? = nil) -> Reminder {
        Reminder(key: key ?? self.key, due: Date(timeIntervalSince1970: seconds))
    }

    func testTheChoicesAreDueFromNow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // 2026-10-29 18:40 in Los Angeles (01:40 UTC the next day).
        let now = Date(timeIntervalSince1970: 1_793_324_400)
        XCTAssertEqual(ReminderChoice.allCases.map { $0.due(after: now, calendar: calendar).timeIntervalSince1970 }, [
            1_793_324_700, 1_793_326_200, 1_793_328_000, 1_793_335_200,
            1_793_376_000, // 2026-10-30 09:00 in Los Angeles
        ])
        XCTAssertEqual(ReminderChoice.allCases.map(\.title), ["In 5 Minutes", "In 30 Minutes", "In 1 Hour", "In 3 Hours", "Tomorrow"])
    }

    func testTheRowSaysWhenItIsDue() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func label(_ seconds: TimeInterval) -> String { Reminder.label(due: now.addingTimeInterval(seconds), now: now) }
        XCTAssertEqual(label(299), "Due in 5 min")
        XCTAssertEqual(label(59 * 60 + 1), "Due in 1 hr", "60 minutes reads as an hour")
        XCTAssertEqual(label(3600), "Due in 1 hr")
        XCTAssertEqual(label(3 * 3600 - 60), "Due in 3 hr")
        XCTAssertEqual(label(36 * 3600), "Due in 2 days")
        XCTAssertEqual(label(24 * 3600), "Due in 1 day")
        XCTAssertEqual(label(0), "Due now")
        XCTAssertEqual(label(-600), "Due now")
    }

    func testSettingAgainReplacesAndRemovingRemoves() {
        let store = InMemoryReminderStore()
        let reminders = Reminders(store: store)
        reminders.set(reminder(at: 2_000_000))
        reminders.set(reminder(at: 2_000_600))
        XCTAssertEqual(reminders[key]?.due, Date(timeIntervalSince1970: 2_000_600))
        XCTAssertEqual(store.load().map(\.due), [Date(timeIntervalSince1970: 2_000_600)], "one per message")
        reminders.remove(key)
        XCTAssertNil(reminders[key])
        XCTAssertEqual(store.load(), [])
    }

    func testRemindersOutliveALaunchInTheirFile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = ReminderKey(server: UUID(), roomID: "#ops/alerts", messageID: LogID("7")!)
        let first = Reminders(store: FileReminderStore(directory: directory))
        first.set(reminder(at: 2_000_000))
        first.set(reminder(at: 1_500_000, other))
        let second = Reminders(store: FileReminderStore(directory: directory))
        XCTAssertEqual(second.byKey, [key: reminder(at: 2_000_000), other: reminder(at: 1_500_000, other)])
        second.removeAll(server: server)
        XCTAssertEqual(Array(second.byKey.keys), [other])
    }

    /// Builds that raised notifications kept each reminder's title and body; their file still loads.
    func testAFileFromABuildWithNotificationsStillLoads() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = """
        [{"body": "Notes from the sync", "due": 1000000, "message": "1793091900000", "room": "general",
          "server": "6C61646C-0000-4000-8000-000000000001", "title": "Ada Okafor in #general"}]
        """
        try Data(old.utf8).write(to: directory.appending(path: "reminders.json"))
        XCTAssertEqual(Reminders(store: FileReminderStore(directory: directory)).byKey,
                       [key: Reminder(key: key, due: Date(timeIntervalSinceReferenceDate: 1_000_000))])
    }

    func testRemovingAServerRemovesItsReminders() async throws {
        let store = await PreviewFixtures.makeStore()
        let home = try XCTUnwrap(store.session(for: PreviewFixtures.homeID))
        let message = try XCTUnwrap(home.timeline("general").first { $0.body?["text"]?.stringValue?.hasPrefix("Notes from the sync") == true })
        let made = Reminder(key: home.reminderKey(for: message), due: Date(timeIntervalSince1970: 2_000_000))
        XCTAssertEqual(made.key, ReminderKey(server: PreviewFixtures.homeID, roomID: "general", messageID: message.messageID))
        store.reminders.set(made)
        await store.remove(PreviewFixtures.homeID)
        XCTAssertTrue(store.reminders.byKey.isEmpty)
    }
}

@MainActor
final class MessageRemindersTests: XCTestCase {
    func testRemindingSetsTheMessagesReminderAndForgettingRemovesIt() async throws {
        let store = await PreviewFixtures.makeStore()
        let home = try XCTUnwrap(store.session(for: PreviewFixtures.homeID))
        let notes = try XCTUnwrap(home.timeline("general").first { $0.plainText.hasPrefix("Notes from the sync") })
        let reminders = MessageReminders(session: home, reminders: Reminders(store: InMemoryReminderStore()))
        XCTAssertNil(reminders.reminder(on: notes))

        reminders.remind(notes, at: Date(timeIntervalSince1970: 1_793_100_000))
        XCTAssertEqual(reminders.reminder(on: notes),
                       Reminder(key: ReminderKey(server: PreviewFixtures.homeID, roomID: "general", messageID: notes.messageID),
                                due: Date(timeIntervalSince1970: 1_793_100_000)))

        reminders.forget(notes)
        XCTAssertNil(reminders.reminder(on: notes))
    }

    func testCustomStartsAnHourFromNow() {
        XCTAssertEqual(MessageReminders.customStart(after: Date(timeIntervalSince1970: 1_793_100_000)), Date(timeIntervalSince1970: 1_793_103_600))
    }
}
