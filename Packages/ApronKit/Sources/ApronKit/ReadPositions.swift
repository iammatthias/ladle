import Foundation
import Synchronization

/// How far this user has read each room on this device, as apron-web's `readPositions`: kept by
/// server, account and room, moved only forward, and never sent to the server. It places the
/// New line on the next visit and counts unread on a server that keeps no read cursors.
public protocol ReadPositionStore: Sendable {
    /// Every position kept for one account, by `room_id`.
    func positions(server: UUID, user: String) -> [String: LogID]
    /// Keeps `position` for the room if it is further than the one kept.
    func advance(_ roomID: String, to position: LogID, server: UUID, user: String)
    /// Re-keys the positions kept for `old` under `new`, keeping the further of the two per room.
    func rename(server: UUID, from old: String, to new: String)
    /// Forgets every position kept for the record, as when it is removed; throws when the
    /// device keeps them anyway.
    func remove(server: UUID) throws
}

/// `read-positions.json` in the store's directory: `{server id: {user id: {room id: message id}}}`,
/// written whole and atomically. A file that cannot be read or written is treated as empty, as
/// apron-web treats blocked storage.
public struct FileReadPositionStore: ReadPositionStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appending(path: "read-positions.json")
    }

    public func positions(server: UUID, user: String) -> [String: LogID] {
        (load()[server.uuidString]?[user] ?? [:]).compactMapValues(LogID.init)
    }

    public func advance(_ roomID: String, to position: LogID, server: UUID, user: String) {
        var all = load()
        let kept = all[server.uuidString, default: [:]][user, default: [:]][roomID].flatMap(LogID.init)
        if let kept, kept >= position { return }
        all[server.uuidString, default: [:]][user, default: [:]][roomID] = position.text
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .prettyPrinted]) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public func rename(server: UUID, from old: String, to new: String) {
        var all = load()
        guard old != new, let moved = all[server.uuidString]?.removeValue(forKey: old) else { return }
        var kept = all[server.uuidString, default: [:]][new, default: [:]]
        for (roomID, position) in moved {
            guard let moved = LogID(position) else { continue }
            if let current = kept[roomID].flatMap(LogID.init), current >= moved { continue }
            kept[roomID] = position
        }
        all[server.uuidString, default: [:]][new] = kept
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .prettyPrinted]) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func remove(server: UUID) throws {
        var all = try read()
        guard all.removeValue(forKey: server.uuidString) != nil else { return }
        try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .prettyPrinted]).write(to: fileURL, options: .atomic)
    }

    private func load() -> [String: [String: [String: String]]] {
        (try? read()) ?? [:]
    }

    /// What the file holds. No file, or one that isn't positions, holds none; a file the device
    /// won't read throws, since what it holds could read later.
    private func read() throws -> [String: [String: [String: String]]] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: [String: String]]] ?? [:]
    }
}

/// For tests and previews.
public final class InMemoryReadPositionStore: ReadPositionStore {
    private let kept = Mutex<[UUID: [String: [String: LogID]]]>([:])

    public init() {}

    public func positions(server: UUID, user: String) -> [String: LogID] {
        kept.withLock { $0[server]?[user] ?? [:] }
    }

    public func advance(_ roomID: String, to position: LogID, server: UUID, user: String) {
        kept.withLock { all in
            if let current = all[server]?[user]?[roomID], current >= position { return }
            all[server, default: [:]][user, default: [:]][roomID] = position
        }
    }

    public func rename(server: UUID, from old: String, to new: String) {
        kept.withLock { all in
            guard old != new, let moved = all[server]?.removeValue(forKey: old) else { return }
            for (roomID, position) in moved {
                if let current = all[server, default: [:]][new]?[roomID], current >= position { continue }
                all[server, default: [:]][new, default: [:]][roomID] = position
            }
        }
    }

    public func remove(server: UUID) {
        kept.withLock { $0[server] = nil }
    }
}
