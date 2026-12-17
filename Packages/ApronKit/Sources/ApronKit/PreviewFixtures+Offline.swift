import Foundation

extension PreviewFixtures {
    /// Home with no network, as you left it: what you did since waits in the outbox, a message, a
    /// reaction on Bram's last message, an edit of your own last one, a mute of random and a new
    /// room, each shown where it will be (apron-web #338, #350).
    @MainActor
    public static func makeOfflineStore() async -> SessionStore {
        let store = await makeStore()
        guard let home = store.session(for: homeID) else { return store }
        store.networkChanged(available: false)
        await home.disconnect()
        let messages = home.timeline(busyRoomID)
        if let bram = messages.last(where: { $0.from.userID == "bram" }) {
            try? await home.toggleReaction("🎉", on: bram.messageID)
        }
        if let mine = messages.last(where: { $0.from.userID == "sam" }) {
            try? await home.edit(MessageEdit(mine), text: MessageText.plain(mine.body) + " (edited on the train)", mentions: [])
        }
        try? await home.setMute("random", .untilChanged)
        _ = try? await home.createRoom(title: "trips", description: "Where we go next")
        try? home.post("Back in an hour, the tunnel has no signal.", in: busyRoomID)
        return store
    }
}
