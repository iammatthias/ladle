import ApronKit
import SwiftUI

/// The servers, as the web's BackendRail: a tile per server, accent when it is the open one, a pip
/// for unread, a count for mentions. On iPhone it is the first screen, a list of tiles with
/// their names and state. On iPad it is the rail at the left of the sidebar.
struct ServerListView: View {
    let store: SessionStore
    var loadError: String?
    let open: (UUID) -> Void
    @Binding var connecting: ConnectRequest?
    @State private var removing: ServerRecord?
    @Environment(\.openPreferences) private var openPreferences

    var body: some View {
        List {
            if let problem = loadError ?? store.saveError ?? store.outboxProblem {
                Callout(title: loadError != nil ? "Your saved servers could not be read"
                            : store.saveError != nil ? "Your server list could not be saved" : "Some unsent actions could not be read") { Text(problem) }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            Section {
                ForEach(store.records) { record in
                    if let session = store.session(for: record.id) {
                        Button { open(record.id) } label: { ServerRow(session: session, shared: store.accounts(on: record.url).count > 1) }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .swipeActions {
                                Button("Remove", systemImage: "trash") { removing = record }.tint(Palette.danger)
                                Button("Edit", systemImage: "pencil") { connecting = ConnectRequest(record: record) }
                            }
                            .contextMenu {
                                Button("Sign In or Edit", systemImage: "pencil") { connecting = ConnectRequest(record: record) }
                                Button("Remove", systemImage: "trash", role: .destructive) { removing = record }
                            }
                    }
                }
            } header: {
                if !store.records.isEmpty { SectionHead(title: "Servers").textCase(nil) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Palette.chrome)
        .overlay {
            if store.records.isEmpty, loadError == nil { NoServers(connecting: $connecting) }
        }
        .navigationTitle("Servers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Preferences", systemImage: "gearshape") { openPreferences() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Add Server", systemImage: "plus") { connecting = ConnectRequest() }
            }
        }
        .removeServerDialog(store: store, removing: $removing)
    }
}

/// One account on one server: the server's tile (with your face on it where another saved
/// account shares the server), its name, who you are there or the connection state, and what is new.
private struct ServerRow: View {
    let session: ServerSession
    /// Another saved record is on the same server, so the account tells the rows apart.
    var shared = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.fixedTypeSize) private var fixedTypeSize

    var body: some View {
        let unread = session.joinedRoomIDs.reduce(0) { $0 + session.unreadCount(in: $1) }
        let mentions = session.joinedRoomIDs.reduce(0) { $0 + session.mentionCount(in: $1) }
        HStack(spacing: Tokens.Space.s3) {
            RailTile(label: session.serverName, image: session.serverAvatarURL, active: false, offline: session.status != .signedIn)
                .accountFace(session, shown: shared)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.serverName).apText(.body, unread > 0 ? .semibold : .medium).foregroundStyle(Palette.ink)
                Text(statusText).apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit((fixedTypeSize ?? typeSize).isAccessibilitySize ? 2 : 1)
            }
            Spacer(minLength: Tokens.Space.s2)
            if mentions > 0 {
                UnreadCount(count: mentions, mentions: true)
            } else if unread > 0 {
                UnreadCount(count: unread)
            }
        }
        .frame(minHeight: Tokens.Size.touchTarget + Tokens.Space.s2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        if session.status == .signedIn {
            return (session.you.map { TextDirection.isolated(session.displayName(for: $0)) } ?? "") + " on " + session.record.url.serverLabel
        }
        return session.unavailableMessage ?? ConnectionState(session.status)?.title(session.record) ?? ""
    }
}

/// The web's rail tile: the server's avatar, or its initials, on a rounded square that rounds
/// into an accent circle when it is the open server.
struct RailTile: View {
    let label: String
    var image: URL?
    let active: Bool
    var offline = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: active ? Tokens.Size.railTile / 2 : Tokens.Radius.lg, style: .continuous)
        Group {
            if let image {
                RemoteImage(url: image, maxPixel: Tokens.Size.railTile * 3)
            } else {
                Text(Avatar.initials(label))
                    .apText(.ui, .bold)
                    .foregroundStyle(active ? Palette.onAccent : Palette.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(active ? Palette.accent : Palette.raised)
            }
        }
        .frame(width: Tokens.Size.railTile, height: Tokens.Size.railTile)
        .clipShape(shape)
        .opacity(offline ? Tokens.Opacity.dim : 1)
        .accessibilityHidden(true)
    }
}

/// The web's BackendRail, for iPad: a column of tiles on the rail ground.
struct ServerRail: View {
    let store: SessionStore
    let selected: UUID?
    let open: (UUID) -> Void
    @Binding var connecting: ConnectRequest?
    @State private var removing: ServerRecord?
    @Environment(\.openPreferences) private var openPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: Tokens.Space.s2) {
                ForEach(store.records) { record in
                    if let session = store.session(for: record.id) { tile(record, session, shared: store.accounts(on: record.url).count > 1) }
                }
                Button { connecting = ConnectRequest() } label: {
                    Image(systemName: "plus")
                        .foregroundStyle(Palette.inkMuted)
                        .frame(width: Tokens.Size.railTile, height: Tokens.Size.railTile)
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.lg, style: .continuous)
                            .strokeBorder(Palette.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .frame(width: Tokens.Size.railW, height: Tokens.Size.touchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Server")
            }
            .padding(.vertical, Tokens.Space.s3)
        }
        .safeAreaInset(edge: .bottom) {
            Button { openPreferences() } label: {
                Image(systemName: "gearshape")
                    .foregroundStyle(Palette.inkMuted)
                    .frame(width: Tokens.Size.railW, height: Tokens.Size.touchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preferences")
            .padding(.bottom, Tokens.Space.s2)
        }
        .frame(width: Tokens.Size.railW)
        .background(Palette.rail)
        .removeServerDialog(store: store, removing: $removing)
    }

    private func tile(_ record: ServerRecord, _ session: ServerSession, shared: Bool) -> some View {
        let active = record.id == selected
        let unread = session.joinedRoomIDs.contains { session.unreadCount(in: $0) > 0 }
        let mentions = session.joinedRoomIDs.reduce(0) { $0 + session.mentionCount(in: $1) }
        return Button { open(record.id) } label: {
            RailTile(label: session.serverName, image: session.serverAvatarURL, active: active, offline: session.status != .signedIn)
                .accountFace(session, shown: shared, corner: .topTrailing)
                .frame(width: Tokens.Size.railW, height: Tokens.Size.touchTarget)
                .overlay(alignment: .leading) {
                    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                        .fill(Palette.ink)
                        .frame(width: 4, height: active ? Tokens.Size.railTile : unread ? 8 : 0)
                }
                .overlay(alignment: .bottomTrailing) {
                    if mentions > 0 { UnreadCount(count: mentions, mentions: true).padding(.trailing, 6).offset(y: 4) }
                }
                .animation(Motion.medium(reduceMotion), value: active)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.unavailableMessage ?? session.serverName)
        .contextMenu {
            Button("Sign In or Edit", systemImage: "pencil") { connecting = ConnectRequest(record: record) }
            Button("Remove", systemImage: "trash", role: .destructive) { removing = record }
        }
        .accessibilityLabel([session.serverName, shared ? session.accountName : nil, record.url.serverLabel, active ? "open" : nil,
                             mentions > 0 ? "\(mentions) mentions" : unread ? "new messages" : nil,
                             session.status == .signedIn ? nil : ConnectionState(session.status)?.title(record), session.unavailableMessage]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The first run: Ladle runs no server, so it points at the Apron project's demo server (in the
/// Add Server sheet) and at hosting your own.
struct NoServers: View {
    @Binding var connecting: ConnectRequest?

    var body: some View {
        EmptyState(title: "No servers yet", detail: "Ladle connects to Apron chat servers. Try the public demo server run by the Apron project, or host your own.") {
            VStack(spacing: Tokens.Space.s1) {
                Button("Add Server") { connecting = ConnectRequest() }.buttonStyle(PrimaryButtonStyle())
                HostYourOwnLink()
            }
        }
    }
}

/// Where the Apron project's own server lives, for running one.
struct HostYourOwnLink: View {
    var body: some View {
        Link(destination: OfficialServer.selfHosting) {
            Label("Host Your Own Server", systemImage: "arrow.up.right")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(GhostButtonStyle(tone: Palette.denim))
        .accessibilityHint("Opens the Apron server project on GitHub")
    }
}

/// What the Connect sheet opens with: a new server, a saved one, another account on a saved
/// server (`like`, whose address, name and origin start the form), or a link's contents. A new
/// record opens once signed in, at the link's room when it named one.
struct ConnectRequest: Identifiable {
    var record: ServerRecord?
    var prefill: TokenPayload?
    /// The link that asked for this server, opened once you sign in.
    var place: ApronLink?
    var like: ServerRecord?
    let id = UUID()
}

extension View {
    /// Your face on the server's tile, where another saved account shares the server. The rail
    /// keeps its mention count at the bottom corner, so the face goes at the top there.
    fileprivate func accountFace(_ session: ServerSession, shown: Bool, corner: Alignment = .bottomTrailing) -> some View {
        overlay(alignment: corner) {
            if shown, let name = session.accountName {
                Avatar(name: name, userID: session.you?.userID ?? session.record.account?.userID ?? session.record.id.uuidString, size: .sm,
                       image: session.accountAvatarURL)
                    .overlay(Circle().strokeBorder(Palette.chrome, lineWidth: 2))
                    .offset(x: 4, y: corner == .topTrailing ? -4 : 4)
            }
        }
    }

    /// Confirms removing a server, since a token-only account cannot be signed in to again. The
    /// account is named where another saved one shares the server.
    func removeServerDialog(store: SessionStore, removing: Binding<ServerRecord?>) -> some View {
        confirmationDialog(removing.wrappedValue.map { "Remove \(store.session(for: $0.id).map(store.heading(for:)) ?? $0.label)?" } ?? "", isPresented: Binding(
            get: { removing.wrappedValue != nil }, set: { if !$0 { removing.wrappedValue = nil } }
        ), titleVisibility: .visible, presenting: removing.wrappedValue) { record in
            Button("Remove Server", role: .destructive) { Task { await store.remove(record.id) } }
        } message: { record in
            let what = store.accounts(on: record.url).count > 1 ? "this account here and its sign-in; the other account on this server stays" : "this server and its sign-in"
            Text(["guest", "token"].contains(record.account?.scheme ?? "token")
                 ? "Ladle forgets \(what). If you signed in with a token or as a guest, you may not get back into this account."
                 : "Ladle forgets \(what). You can add it again and sign in with your email.")
        }
    }
}
