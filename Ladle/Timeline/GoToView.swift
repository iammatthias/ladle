import ApronKit
import SwiftUI

/// apron-web's search dialog, Search Local History, with its two modes (#220, #224): rooms and
/// threads (⌘K) and messages (⌘F), switched by the segmented control under the title (#225), as
/// a scope bar sits under a search field, or with either key inside it.
struct FindSheet: View {
    enum Mode: String, Identifiable, CaseIterable {
        case rooms = "Rooms and Threads", messages = "Messages"
        var id: String { rawValue }
    }

    let session: ServerSession
    let roomID: String?
    @State var mode: Mode
    /// A room or thread picked: opened once the sheet has gone.
    let open: (String) -> Void
    /// The renderer's typed words, which it cannot type.
    var startingText = ""
    var focusesField = true

    var body: some View {
        Group {
            switch mode {
            case .rooms:
                GoToView(session: session, open: open, startingText: startingText, focusesField: focusesField, modes: $mode)
            case .messages:
                SearchView(session: session, initial: ServerSession.searchStart(in: roomID), focusesField: focusesField, modes: $mode)
            }
        }
        .background {
            HiddenShortcuts(actions: [.goTo, .searchHistory]) { mode = $0 == .goTo ? .rooms : .messages }
        }
    }
}

/// Search's two modes, under the title of whichever mode's navigation bar shows.
struct FindModes: View {
    @Binding var mode: FindSheet.Mode

    var body: some View {
        Picker("Search for", selection: $mode) {
            ForEach(FindSheet.Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, Tokens.Space.s4)
        .padding(.bottom, Tokens.Space.s2)
        .background(Palette.chrome)
    }
}

/// Search's rooms and threads (#220, #224, #225): those this device knows of by name
/// (`RoomFinder`), joined ones under Joined, the rest under Not joined, each heading with how
/// many it holds, and each result as `FoundRoomRow`.
/// `room:` narrows it to a room's threads, as → at the end of the field does on a highlighted
/// room, and lists that room's threads you haven't joined from the server (`listThreads`), the
/// line after the results saying how many; Backspace there takes the filter away. ↑ ↓ move the
/// highlight and Return opens it: a joined room as a mention does, any other to read without
/// joining, as its link does (`openRoom`).
struct GoToView: View {
    let session: ServerSession
    let open: (String) -> Void
    @State private var query: String
    @State private var selection: TextSelection?
    /// The highlighted result, by id, so it stays on its room while results change.
    @State private var highlighted: String?
    @FocusState private var focused: Bool
    /// Each scoped room's listing of its threads, by `room_id`: once while the sheet is open.
    @State private var listings: [String: RoomFinder.ThreadsListing] = [:]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openPreferences) private var openPreferences
    @Environment(\.fixedNow) private var fixedNow
    var focusesField = true
    var modes: Binding<FindSheet.Mode>?

    init(session: ServerSession, open: @escaping (String) -> Void, startingText: String = "", focusesField: Bool = true,
         modes: Binding<FindSheet.Mode>? = nil) {
        self.session = session
        self.open = open
        self.focusesField = focusesField
        self.modes = modes
        _query = State(initialValue: startingText)
        _selection = State(initialValue: TextSelection(insertionPoint: startingText.endIndex))
    }

    private var parsed: SearchQuery { LocalSearch.parse(query) }
    private var results: RoomFinder.Results { RoomFinder.rank(session.knownRooms, text: parsed.text, rooms: parsed.rooms) }

    var body: some View {
        let results = results
        let shown = results.rooms.map(\.room)
        let current = highlighted.flatMap { id in shown.first { $0.id == id } } ?? shown.first
        NavigationStack {
            List {
                Section {
                    TextField("Room or thread, room:#name", text: $query, selection: $selection)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focused)
                        .accessibilityLabel("Go to")
                        .onSubmit { if let current { pick(current.id) } }
                        .onKeyPress(phases: [.down, .repeat]) { press in key(press, shown: shown, current: current) }
                    ForEach(suggestions, id: \.value) { suggestion in
                        Button { take(suggestion.value) } label: {
                            HStack {
                                Text(suggestion.label).apText(.ui).foregroundStyle(Palette.ink)
                                Spacer()
                                Text(suggestion.value).apText(.sm).foregroundStyle(Palette.inkMuted)
                            }
                        }
                    }
                }
                .listRowBackground(Palette.raised)
                ForEach([true, false], id: \.self) { joined in
                    let rows = results.rooms.filter { $0.room.joined == joined }
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows, id: \.room.id) { found in
                                Button { pick(found.room.id) } label: {
                                    FoundRoomRow(session: session, room: found.room, parts: LocalSearch.snippet(found.room.title, found: RoomFinder.wanted(parsed.text), width: 200),
                                                 parent: results.scope.count == 1 ? nil : found.room.parentRoomID.map(session.title(of:)), now: fixedNow ?? .now)
                                        .accessibilityAddTraits(found.room.id == current?.id ? .isSelected : [])
                                }
                                    .buttonStyle(.plain)
                                    .listRowBackground(found.room.id == current?.id ? Palette.hover : Palette.raised)
                            }
                        } header: {
                            HStack {
                                Text(joined ? "Joined" : "Not joined")
                                Spacer()
                                Text(rows.count.formatted()).fontWeight(.regular)
                            }
                            .formHeader()
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if let scoped = listedRoom(results), let listing = listings[scoped.id] {
                    Section {
                        if listing.failed {
                            Button("Try Again") { list(scoped.id) }
                        }
                    } footer: {
                        Text(listing.note(title: scoped.title)).formFooter()
                    }
                    .listRowBackground(Palette.raised)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.chrome)
            .safeAreaInset(edge: .top, spacing: 0) { if let modes { FindModes(mode: modes) } }
            .navigationTitle("Search Local History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if let kept = session.searchKept {
                    ToolbarItem(placement: .primaryAction) {
                        Button(kept) {
                            dismiss()
                            openPreferences(.history)
                        }
                        .accessibilityLabel("\(kept) of history kept, in Preferences")
                    }
                }
            }
            .task(id: listedRoom(results)?.id) {
                if let id = listedRoom(results)?.id, listings[id] == nil { list(id) }
            }
            .onAppear { if focusesField { focused = true } }
        }
    }

    /// The room `room:` names, whose threads you haven't joined the server lists: one, where the
    /// server lists rooms and you are signed in.
    private func listedRoom(_ results: RoomFinder.Results) -> RoomFinder.KnownRoom? {
        guard results.scope.count == 1, session.status == .signedIn, session.server?.has("rooms") == true else { return nil }
        return results.scope.first
    }

    /// Lists a room's threads you haven't joined, once, or again when Try Again asks after it failed.
    private func list(_ roomID: String) {
        listings[roomID] = .listing
        Task {
            do {
                listings[roomID] = .listed(try await session.listThreads(of: roomID))
            } catch {
                listings[roomID] = .failed(errorText(error))
            }
        }
    }

    /// ↑ ↓ through the results, → on a room at the end of the field to its threads, Backspace at
    /// the end of `room:#id ` to take the filter away.
    private func key(_ press: KeyPress, shown: [RoomFinder.KnownRoom], current: RoomFinder.KnownRoom?) -> KeyPress.Result {
        let atEnd = selection.map { if case .selection(let range) = $0.indices { range.isEmpty && range.lowerBound == query.endIndex } else { false } } ?? true
        switch press.key {
        case .downArrow, .upArrow:
            guard !shown.isEmpty, press.modifiers.isEmpty, suggestions.isEmpty else { return .ignored }
            let at = current.flatMap { room in shown.firstIndex { $0.id == room.id } } ?? 0
            highlighted = shown[(at + (press.key == .downArrow ? 1 : shown.count - 1)) % shown.count].id
            return .handled
        case .rightArrow:
            guard atEnd, let chord = Shortcuts.Chord(press), Shortcuts.action(for: chord, in: .goTo) == .threadsOfRoom,
                  let current, !current.isThread else { return .ignored }
            setQuery("room:#\(current.id) ")
            highlighted = nil
            return .handled
        case .delete:
            guard atEnd, parsed.text.isEmpty, !parsed.rooms.isEmpty else { return .ignored }
            setQuery("")
            return .handled
        default:
            return .ignored
        }
    }

    private func setQuery(_ text: String) {
        query = text
        selection = TextSelection(insertionPoint: text.endIndex)
    }

    /// The `room:` value at the caret.
    private var filter: FilterAtCaret? {
        guard case .selection(let range)? = selection?.indices, range.isEmpty else { return nil }
        let found = LocalSearch.filterAtCaret(query, caret: query.utf16.distance(from: query.startIndex, to: range.lowerBound))
        return found?.kind == .rooms ? found : nil
    }

    /// Rooms for `room:` at the caret, as Search Local History suggests them; never threads.
    private var suggestions: [(label: String, value: String)] {
        guard let filter else { return [] }
        return RoomMentions.search(session.roomSuggestions.filter { !$0.isThread }, filter.typed).map { ($0.title, "#\($0.id)") }
    }

    private func take(_ value: String) {
        guard let filter else { return }
        let next = LocalSearch.withFilterValue(query, at: filter, value: value)
        query = next.query
        selection = TextSelection(insertionPoint: String.Index(utf16Offset: next.caret, in: next.query))
    }

    private func pick(_ id: String) {
        open(id)
        dismiss()
    }
}

/// A room's or thread's result (apron-web #225): a # for a room, a hooked arrow for a thread or a
/// private room's faces; its title with what matched marked, a lock if private, muted where it
/// isn't joined; under it a thread's room, else what the room is about, and when one not joined
/// was last active; at its end a bell-off when muted and what's new in it.
struct FoundRoomRow: View {
    let session: ServerSession
    let room: RoomFinder.KnownRoom
    let parts: [SnippetPart]
    /// A thread's room, where the search isn't that room's threads.
    let parent: String?
    let now: Date

    var body: some View {
        let unread = session.unreadCount(in: room.id)
        let mentions = session.mentionCount(in: room.id)
        let muted = session.mute(of: room.id) != nil
        let faced = !room.isThread && session.isPrivateRoom(room.id)
        HStack(spacing: Tokens.Space.s3) {
            Group {
                if faced {
                    Faces(session: session, people: session.faces(of: room.id))
                } else {
                    Image(systemName: room.isThread ? "arrow.turn.down.right" : "number").imageScale(.small)
                }
            }
            .foregroundStyle(Palette.inkMuted)
            .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Tokens.Space.s1) {
                    Text(marked)
                        .apText(.ui, room.joined ? .semibold : .regular)
                        .foregroundStyle(room.joined ? Palette.ink : Palette.inkMuted)
                        .lineLimit(1)
                    if room.isPrivate, !faced { Lock() }
                }
                if let detail {
                    EmojiText(text: detail, catalog: session.emojiCatalog, role: .sm)
                        .apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit(1)
                }
            }
            Spacer(minLength: Tokens.Space.s2)
            if muted { MutedBell() }
            if mentions > 0 {
                UnreadCount(count: mentions, mentions: true, quiet: muted)
            } else if unread > 0 {
                UnreadCount(count: unread, quiet: muted)
            }
        }
        .padding(.vertical, Tokens.Space.s1)
        .frame(minHeight: Tokens.Size.touchTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(unread: unread, mentions: mentions, muted: muted))
        .task(id: session.server?.emojiCatalogURL) { await session.loadEmojiCatalog(for: room.description) }
    }

    /// The title with each run that matched marked, as the web's `<mark>`.
    private var marked: AttributedString {
        parts.reduce(into: AttributedString()) { text, part in
            var run = AttributedString(part.text)
            if part.match { run.backgroundColor = Palette.accentSoft }
            text += run
        }
    }

    private var lastActive: Date? {
        room.joined ? nil : room.activeID.map { Date(timeIntervalSince1970: (Double($0.text) ?? 0) / 1000) }
    }

    /// A thread's room, else what the room is about; and when one not joined was last active.
    private var detail: AttributedString? {
        let place = parent.map { AttributedString("in \($0)") } ?? room.description.map { descriptionText($0, session.emojiCatalog) }
        let ago = lastActive.map { LastActive.words($0, now: now) }.map { $0 == "now" ? "active now" : "active \($0) ago" }
        let lines = [place, ago.map { AttributedString($0) }].compactMap { $0 }
        guard var text = lines.first else { return nil }
        for line in lines.dropFirst() { text += AttributedString(" · ") + line }
        return text
    }

    private func spoken(unread: Int, mentions: Int, muted: Bool) -> String {
        var words = [room.title, room.isThread ? "thread" : "room"]
        if let parent { words.append("in \(parent)") }
        if room.isPrivate { words.append("private") }
        if muted { words.append("muted") }
        if mentions > 0 { words.append("\(mentions) \(mentions == 1 ? "mention" : "mentions") of you") }
        if unread > 0 { words.append("\(unread) new") }
        if !room.joined { words.append("not joined") }
        if let lastActive { words.append("last active \(lastActive.formatted(.relative(presentation: .named)))") }
        if parent == nil, let description = room.description { words.append(EmojiKeys.spoken(description, catalog: session.emojiCatalog)) }
        return words.joined(separator: ", ")
    }
}
