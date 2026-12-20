import ApronKit
import SwiftUI

/// One action waiting in the outbox, where it will show: what it does and when it goes ("Reacts
/// once reconnected"), or that it was refused, with the server's words, Retry and Discard.
struct QueuedActionLine: View {
    let session: ServerSession
    let action: QueuedAction

    var body: some View {
        let failed = if case .failed = action.state { true } else { false }
        Label(session.words(for: action), systemImage: failed ? "exclamationmark.circle" : "clock")
            .apText(.sm).foregroundStyle(failed ? Palette.danger : Palette.inkMuted)
            .padding(.top, Tokens.Space.s1)
        if failed {
            HStack(spacing: Tokens.Space.s2) {
                Button("Retry") { try? session.retry(action.id) }.buttonStyle(GhostButtonStyle(tone: Palette.accent))
                Button("Discard", role: .destructive) { try? session.discard(action.id) }.buttonStyle(GhostButtonStyle(tone: Palette.danger))
            }
        }
    }
}

/// A room's joins, leaves and mutes waiting in the outbox, above the composer.
struct QueuedRoomActions: View {
    let session: ServerSession
    let roomID: String

    var body: some View {
        let actions = session.queuedRoomActions(roomID)
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(actions) { QueuedActionLine(session: session, action: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s4)
            .padding(.bottom, Tokens.Space.s1)
        }
    }
}
