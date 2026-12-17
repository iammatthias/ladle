import Foundation
import Observation

/// An edit of a room's or thread's title and description as far as it has got, with both as they
/// read when it began (apron-web #299's `SavedDraft` `title` and `base`).
public struct RoomEditDraft: Hashable, Sendable {
    public var title: String
    public var description: String
    public let baseTitle: String
    public let baseDescription: String

    public init(title: String, description: String) {
        self.init(title: title, description: description, baseTitle: title, baseDescription: description)
    }

    init(title: String, description: String, baseTitle: String, baseDescription: String) {
        self.title = title
        self.description = description
        self.baseTitle = baseTitle
        self.baseDescription = baseDescription
    }

    public var isChanged: Bool { title != baseTitle || description != baseDescription }

    /// Whether saving would replace a change someone else made since the edit began: the room now
    /// reads otherwise than it did then, and otherwise than this edit would make it.
    public func replacesOthers(title current: String, description currentDescription: String) -> Bool {
        (current != baseTitle && current != title) || (currentDescription != baseDescription && currentDescription != description)
    }
}

/// Every unsaved edit of a room's or thread's title and description on this device, by server and
/// `room_id`, kept across launches until saved or discarded (apron-web #299), in
/// `room-edit-drafts.json` beside `servers.json`; a file that cannot be read keeps none.
@MainActor
@Observable
public final class RoomEditDrafts {
    private var drafts: [DraftKey: RoomEditDraft] = [:]
    @ObservationIgnored private let fileURL: URL?

    /// `directory` nil keeps them in memory only.
    public init(directory: URL? = nil) {
        fileURL = directory?.appending(path: "room-edit-drafts.json")
        guard let fileURL, let data = try? Data(contentsOf: fileURL), let json = try? JSONValue(parsing: data) else { return }
        for entry in json.arrayValue ?? [] {
            guard let server = entry["server"]?.stringValue.flatMap(UUID.init(uuidString:)), let room = entry["room"]?.stringValue,
                  let title = entry["title"]?.stringValue, let description = entry["description"]?.stringValue,
                  let baseTitle = entry["base_title"]?.stringValue, let baseDescription = entry["base_description"]?.stringValue else { continue }
            drafts[DraftKey(server: server, roomID: room)] = RoomEditDraft(title: title, description: description, baseTitle: baseTitle, baseDescription: baseDescription)
        }
    }

    public subscript(key: DraftKey) -> RoomEditDraft? { drafts[key] }

    /// The kept edit, else a new one from the room as it reads.
    public func begin(_ key: DraftKey, title: String, description: String) -> RoomEditDraft {
        drafts[key] ?? RoomEditDraft(title: title, description: description)
    }

    /// Keeps the edit as it now reads; one that changes nothing is let go.
    public func keep(_ key: DraftKey, _ draft: RoomEditDraft) {
        drafts[key] = draft.isChanged ? draft : nil
        save()
    }

    /// Forgets it: saved, or discarded.
    public func discard(_ key: DraftKey) {
        guard drafts.removeValue(forKey: key) != nil else { return }
        save()
    }

    /// Forgets a server's, as it goes.
    public func removeAll(server: UUID) {
        drafts = drafts.filter { $0.key.server != server }
        save()
    }

    private func save() {
        guard let fileURL else { return }
        let json = JSONValue.array(drafts.map { key, draft in
            ["server": .string(key.server.uuidString), "room": .string(key.roomID), "title": .string(draft.title),
             "description": .string(draft.description), "base_title": .string(draft.baseTitle), "base_description": .string(draft.baseDescription)]
        })
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? json.serializedData().write(to: fileURL, options: .atomic)
    }
}
