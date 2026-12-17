import ApronKit
import PhotosUI
import SwiftUI

/// The web's Composer: one raised box with a strong edge that turns accent on focus, the field,
/// and Send. A reply or edit shows its line above the box. Typing `@` opens the mention list
/// above it (the web's MentionPicker), and typing a command word after `/` lists the commands
/// the server's `/help` gives this user, with their usage and what they do. With a hardware
/// keyboard, Return sends and Shift-Return starts a new line; Escape cancels a reply or edit.
/// While a list shows, ↑ and ↓ move its highlighted row, Tab and Return pick it, and Escape
/// puts the list away (`SuggestionCursor`), as the web's AutocompletePicker. Text is held to
/// `TextLimit`: a counter shows in the last 512 bytes, and past the limit Send is off and the
/// composer says why.
///
/// With capability `embed:upload`, the attach menu adds photos and videos (PhotosPicker), a
/// photo or video from the camera, files (the document picker), a voice note, or a pasted image.
/// Each shows above the box as a tile while it is fitted to the server, and goes out with the
/// message (§4.8.4). Without the capability the menu is not there. Where the server states what
/// it takes (`UploadOffer`), the pickers show only that, the rest is greyed out, and the menu
/// says what the server takes.
///
/// A link to GitHub, YouTube, X, Bluesky or Wikipedia shows its card above the box, as the web's
/// link previews: built from the URL at once, then from the site's public API once typing pauses
/// (`DraftLinkPreviews`). Each goes out with the message as a `link` embed unless its (x) takes
/// it off the draft. A command, an edit and a composer that can't write show none.
///
/// Once a draft has a line break, Expand opens the full panel (apron-web #229, #245): the box takes
/// three quarters of the pane (`paneHeight`), the timeline keeping the rest above it, with a
/// formatting toolbar, Write and Preview, and Collapse. There Return starts a line, ⌘Return
/// sends and Escape collapses; it closes once the draft is sent. Past one line, by a line break
/// or by wrapping, the field takes the box's width and the buttons drop to a row under it.
///
/// Typing live (`/live`, `live`), the draft is a message everyone already sees as it is typed: a
/// line above the box leads with a Live tag and its blinking dot, says so, and ends with a Stop
/// button that takes the message back (`onStopLive`, with capability `edit`), Send finishes it
/// even with the field empty, and there are no attachments, link previews or commands.
struct ComposerView: View {
    let session: ServerSession
    let roomID: String
    @Binding var draft: ComposerDraft
    /// Where fitted files are kept while the draft holds them (`Drafts.staging`).
    let staging: URL
    let onSend: (ComposerDraft) -> Void
    /// Send while a wait holds it back: the notice shows again if it was put away.
    var onHeld: () -> Void = {}
    var onProblem: (String) -> Void = { _ in }
    /// The draft is the message being typed live.
    var live = false
    /// Takes the live message back, keeping the draft; nil where the server can't delete it.
    var onStopLive: (() -> Void)?
    /// ↑ in the empty field (#218): the keyboard goes up to the messages.
    var onToMessages: (() -> Void)?
    /// A tap on the tab goes to the message replied to or edited (#368).
    var onJump: ((LogID) -> Void)?
    /// Each change puts the keyboard back in the field: Escape or ↓ from the messages.
    var focusRequest = 0
    /// The conversation pane's height, which the full panel takes three quarters of.
    var paneHeight: CGFloat = 0
    @FocusState private var focused: Bool
    @State private var selection: TextSelection?
    /// The full panel, while open: in Write or in Preview.
    @State private var panel: ComposerPanel.Mode?
    /// The draft's length when it wrapped onto a second line: the field stays grown until the
    /// draft is shorter than that, so it doesn't flip back as the wider field unwraps it.
    @State private var grownAt: Int?
    @Environment(\.shotPins) private var shotPins
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var usingCamera = false
    @State private var recorder = VoiceRecorder()
    @State private var cursor = SuggestionCursor()
    /// The command reference `/help` and Browse all commands open.
    @State private var showsReference = false
    /// The embed whose × is asking before the edit leaves it out.
    @State private var removing: EmbedTile?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let list = suggestions {
                    let row = SuggestionRows(highlighted: cursor.highlighted(count: list.count), showsKey: sizeClass == .regular,
                                             hover: { cursor.hover($0) }, pick: { pick($0, of: list) })
                    switch list {
                    case .commands(let found): CommandSuggestions(rows: found, list: row)
                    case .mentions(let found): MentionPicker(session: session, items: found, rows: row)
                    case .emoji(let found): EmojiSuggestions(emoji: found, rows: row)
                    case .rooms(let found): RoomSuggestions(rooms: found, rows: row)
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.s4)
            .padding(.bottom, Tokens.Space.s1)
            if let named = namedCommand {
                CommandCard(command: named)
                    .padding(.horizontal, Tokens.Space.s4)
                    .padding(.bottom, Tokens.Space.s1)
            }
            if live { liveLine }
            if let edit = draft.field.edit, let reply = edit.replyTo {
                HStack(spacing: Tokens.Space.s2) {
                    replyLine(reply)
                        .apText(.ui)
                        .foregroundStyle(Palette.inkMuted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Remove Reply Reference", systemImage: "xmark") { draft.field.edit?.removesReply = true }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Palette.inkMuted)
                        .touchTarget()
                }
                .padding(.leading, Tokens.Space.s4)
                .padding(.trailing, Tokens.Space.s2)
            }
            if textLimit.isOver {
                Label("Too long to send by \(-textLimit.remaining) bytes. A message holds \(TextLimit.maxBytes.formatted()) bytes of text; emoji and accented letters take more than one.",
                      systemImage: "exclamationmark.circle")
                    .apText(.sm)
                    .foregroundStyle(Palette.danger)
                    .padding(.horizontal, Tokens.Space.s4)
            }
            if !linkPreviews.isEmpty {
                LinkPreviewTray(previews: linkPreviews, gate: session.mediaGate, settings: session.mediaSettings) { url in
                    draft.dismissedPreviews.append(url)
                    focused = true
                }
            }
            if let edit = draft.field.edit {
                if !edit.tiles.isEmpty {
                    AttachmentTray(label: "Attachments") {
                        ForEach(edit.tiles) { tile in
                            AttachmentTile(name: tile.name, detail: tile.detail, preview: preview(of: tile),
                                           rename: tile.renamable ? { draft.field.edit?.rename(tile, to: $0) } : nil,
                                           remove: session.mayRemove(tile) ? { removeEmbed(tile) } : nil)
                        }
                    }
                }
            } else if !draft.files.isEmpty {
                AttachmentTray(files: $draft.files)
            }
            if let tab = session.composerTab(for: draft.field.mode) { tabView(tab) }
            Group {
                if case .recording(let since) = recorder.state {
                    RecordingBar(since: since, cancel: { recorder.cancel() }, done: {
                        if let clip = recorder.finish() { attach(contentType: "audio/mp4") { clip } }
                    })
                } else if let panel {
                    fullPanel(panel)
                } else if grown {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .bottom, spacing: Tokens.Space.s2) {
                            commandTag
                            textField
                        }
                        HStack(spacing: Tokens.Space.s2) {
                            attachButton
                            Spacer(minLength: 0)
                            controls
                        }
                    }
                } else {
                    HStack(alignment: .bottom, spacing: Tokens.Space.s2) {
                        attachButton
                        commandTag
                        textField
                        controls
                    }
                }
            }
            .padding(.vertical, Tokens.Space.s1)
            .padding(.leading, canAttach ? Tokens.Space.s1 : Tokens.Space.s3)
            .padding(.trailing, Tokens.Space.s1)
            .background(Palette.raised, in: fieldShape)
            .overlay(fieldShape.strokeBorder(focused ? Palette.accent : Palette.lineStrong))
            .opacity(canWrite ? 1 : Tokens.Opacity.disabled)
            .padding(.horizontal, Tokens.Space.s4)
            .padding(.top, draft.field.mode == .new ? Tokens.Space.s2 : 0)
            .padding(.bottom, Tokens.Space.s2)
        }
        .animation(Motion.fast(reduceMotion), value: draft.field.query)
        .task(id: typingCommand && session.status == .signedIn) {
            if typingCommand { await session.loadCommands(in: roomID) }
        }
        .task(id: typingEmoji) { if typingEmoji { await session.loadEmojiCatalog() } }
        .onChange(of: draft.field.text, initial: true) {
            // A command's arguments list what they're typed for, so the list's kind is that one's.
            let query = if case .commands = suggestions { draft.field.query } else { draft.field.argumentQuery }
            cursor.follow(query, text: draft.field.text)
        }
        .sheet(isPresented: $showsReference) {
            CommandReferenceSheet(session: session, roomID: roomID) { command in
                showsReference = false
                draft.field.insert(command)
                focused = true
            }
        }
        .onChange(of: draft.field.text) { old, new in
            // A line break on a list item carries the list on; `-[] ` becomes a checkbox (#243).
            if !isCommand, let edit = ListContinue.typed(from: old, to: new) { apply(edit) }
            // Only what was typed in the field: a draft swapped in while it is not focused stays as it is.
            else if focused, let change = QuoteContinue.typed(from: old, to: new) {
                draft.field.text = change.text
                selection = TextSelection(insertionPoint: change.caret)
            }
            // Sent from any path, or emptied: the panel closes.
            if new.isEmpty { panel = nil }
            if let grownAt, !new.contains("\n"), new.utf16.count < grownAt { self.grownAt = nil }
        }
        .onChange(of: roomID) { panel = nil }
        .onAppear { if let pinned = shotPins.composer { panel = pinned } }
        .onChange(of: draft.field.text) {
            // Typing in the composer, never the editor, says so (§4.6), as the web's `composerInput`.
            if !draft.field.isEdit { session.composerChanged(draft.field.text, in: roomID) }
            if draft.field.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !draft.dismissedPreviews.isEmpty { draft.dismissedPreviews = [] }
        }
        .task(id: previewsShown ? draft.field.text : nil) {
            // Looked up once typing pauses, so a half-typed URL isn't; a lookup already asked
            // goes on when typing resumes.
            let text = draft.field.text
            guard previewsShown, !session.linkPreviews.links(in: text).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            Task { await session.linkPreviews.prefetch(text) }
        }
        .onChange(of: draft.field.mode, initial: true) { if draft.field.mode != .new { focused = true } }
        .onChange(of: focusRequest) { focused = true }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 10,
                      matching: .any(of: (offer.images ? [.images] : []) + (offer.videos ? [.videos] : [])), preferredItemEncoding: .compatible)
        .onChange(of: photoItems) {
            for item in photoItems {
                attach(contentType: nil) {
                    guard let file = try await item.loadTransferable(type: ImportedFile.self) else { throw CocoaError(.fileReadUnknown) }
                    return file.url
                }
            }
            photoItems = []
        }
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: offer.contentTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): for url in urls { attach(contentType: nil) { url } }
            case .failure(let error): onProblem(errorText(error))
            }
        }
        .fullScreenCover(isPresented: $usingCamera) {
            CameraPicker(videos: offer.videos) { url in attach(contentType: nil) { url } }.ignoresSafeArea()
        }
        .onChange(of: recorder.state) {
            if recorder.state == .denied { onProblem("Ladle can't use the microphone. Allow it in Settings to record voice notes.") }
        }
        .confirmationDialog(removing?.removeQuestion ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { tile in
            Button(tile.embed.kind == "upload" ? "Remove" : "Stop", role: .destructive) { draft.field.edit?.remove(tile) }
        }
    }

    /// An embed's × in the editor, which asks first where something goes with it, as apron-web
    /// asks before removing one; the save then leaves it out.
    private func removeEmbed(_ tile: EmbedTile) {
        if tile.removeQuestion == nil { draft.field.edit?.remove(tile) } else { removing = tile }
    }

    private func preview(of tile: EmbedTile) -> TilePreview {
        let gate = session.mediaGate
        switch tile.embed.upload {
        case .image(let media):
            return gate.allows(media.url) ? .image(media.url, aspect: media.aspectRatio.map { CGFloat($0) }) : .glyph("photo")
        case .video: return .glyph("film")
        case .audio(let media): return gate.allows(media.url) ? .audio(media.url) : .glyph("waveform")
        case .file: return .glyph(FileCard.symbol(for: tile.name))
        case .pending: return .glyph("arrow.up.circle")
        case nil: return .glyph("link")
        }
    }

    private func replyLine(_ id: LogID) -> Text {
        guard let message = session.store.message(id) else { return Text("Replying to a message") }
        let who = Text(TextDirection.isolated(session.displayName(for: message.from))).fontWeight(.semibold).foregroundStyle(Palette.ink)
        return Text("Replying to \(who)")
    }

    /// What typing live means, over the box, with Stop where the message can be taken back. The tag
    /// sits here rather than in the box so the text keeps the field's full width.
    private var liveLine: some View {
        HStack(spacing: Tokens.Space.s2) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.Space.s1))
                : AnyLayout(HStackLayout(spacing: Tokens.Space.s2))
            layout {
                LiveTag()
                Text("Everyone sees this as you type. Send finishes it.")
                    .apText(.ui)
                    .foregroundStyle(Palette.inkMuted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let onStopLive {
                Button("Stop Typing Live", systemImage: "xmark", action: onStopLive)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Palette.inkMuted)
                    .touchTarget()
                    .accessibilityHint("Deletes the live message and keeps what you typed")
            }
        }
        .padding(.leading, Tokens.Space.s4)
        .padding(.trailing, Tokens.Space.s2)
    }

    /// A draft that goes to the server as a command (§4.1), as apron-web's composer shows it: a
    /// Command tag, the line in monospace, and Run in Send's place.
    private var isCommand: Bool {
        !live && draft.field.edit == nil && session.server?.has("command") == true && ServerSession.Draft(text: draft.field.text).isCommand
    }

    @ViewBuilder
    private var attachButton: some View {
        if canAttach { attachMenu }
    }

    @ViewBuilder
    private var commandTag: some View {
        if isCommand {
            Text("Command")
                .apText(.ui, .medium)
                .foregroundStyle(Palette.inkMuted)
                .padding(.horizontal, Tokens.Space.s2)
                .frame(height: Tokens.Control.md)
                .background(Palette.hover, in: Capsule())
                .accessibilityLabel("Command, sent to the server, not posted")
        }
    }

    private var textField: some View {
        TextField(placeholder, text: $draft.field.text, selection: $selection, axis: .vertical)
            // Names are case-sensitive: a capital the keyboard adds would make another command (apron-web #298).
            .textInputAutocapitalization(isCommand ? .never : .sentences)
            .autocorrectionDisabled(isCommand)
            .apText(isCommand ? .ui : .field, mono: isCommand)
            .foregroundStyle(Palette.ink)
            .lineLimit(1 ... 8)
            .focused($focused)
            .disabled(!canWrite)
            .padding(.vertical, Tokens.Space.s1 + 3)
            .padding(.horizontal, Tokens.Space.s1)
            .frame(minHeight: Self.oneLine, alignment: .center)
            .onGeometryChange(for: Bool.self) { $0.size.height > Self.oneLine + 8 } action: { wrapped in
                // Wrapped onto a second line without a line break: grown from this length on.
                if wrapped, grownAt == nil, !draft.field.text.contains("\n") { grownAt = draft.field.text.utf16.count }
            }
            .onKeyPress(.return, phases: .down) { press in
                guard !press.modifiers.contains(.shift) else { return .ignored }
                if !press.modifiers.contains(.command), use(.enter) { return .handled }
                send()
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .tab, .escape], phases: .down) { press in
                let key: SuggestionCursor.Key = switch press.key {
                case .upArrow: .up
                case .downArrow: .down
                case .tab: .tab
                default: .escape
                }
                if use(key) { return .handled }
                if let onToMessages, let chord = Shortcuts.Chord(press), Shortcuts.action(for: chord, in: .composer) == .toMessages,
                   draft.field.text.isEmpty, draft.files.isEmpty {
                    onToMessages()
                    return .handled
                }
                return .ignored
            }
    }

    /// The field's height with one line in it.
    private static var oneLine: CGFloat { Tokens.Control.md + Tokens.Space.s2 * 2 - Tokens.Space.s2 }

    /// Past one line, by a line break or by wrapping: the buttons go to a row under the field.
    private var grown: Bool { draft.field.text.contains("\n") || grownAt != nil }

    /// Expand, once the draft has a line break (#245); never for a command or live text.
    private var expandable: Bool { draft.field.text.contains("\n") && !isCommand && !live }

    /// Expand, the byte counter, and Send (or its countdown), at the row's end.
    @ViewBuilder
    private var controls: some View {
        if expandable {
            Button("Expand Composer", systemImage: "arrow.up.left.and.arrow.down.right") { open(.write) }
                .labelStyle(.iconOnly)
                .foregroundStyle(Palette.inkMuted)
                .frame(height: Tokens.Control.md)
                .touchTarget()
                .transition(.opacity)
                .accessibilityHint("Opens the full panel, with formatting and Preview")
        }
        counter
        sendButton
    }

    @ViewBuilder
    private var counter: some View {
        if textLimit.showsCounter {
            Text(textLimit.remaining.formatted())
                .apText(.sm, .medium)
                .monospacedDigit()
                .foregroundStyle(textLimit.isOver ? Palette.danger : Palette.inkMuted)
                .frame(minHeight: Tokens.Control.md)
                .accessibilityLabel(textLimit.isOver ? "\(-textLimit.remaining) bytes over the limit" : "\(textLimit.remaining) bytes left")
        }
    }

    @ViewBuilder
    private var sendButton: some View {
        // While the server asked sending to wait, Send counts down and the draft stays, as the web's.
        if let wait = session.composerWait(withFiles: !draft.files.isEmpty) {
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, wait.until.timeIntervalSince(context.date))
                Button { onHeld() } label: {
                    Label(WaitWords.countdown(left, long: left >= WaitWords.long), systemImage: "hourglass")
                        .labelStyle(TightLabel())
                        .monospacedDigit()
                }
                .buttonStyle(PrimaryButtonStyle())
                .opacity(0.6)
                .accessibilityLabel("Send again in \(WaitWords.spoken(left, long: left >= WaitWords.long))")
            }
        } else {
            Button(isCommand ? "Run" : draft.field.isEdit ? "Save" : "Send") { send() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canSend)
                .accessibilityLabel(isCommand ? "Run command" : draft.field.isEdit ? "Save changes" : "Send message")
                .shortcut(.send)
        }
    }

    private func open(_ mode: ComposerPanel.Mode) {
        withAnimation(Motion.fast(reduceMotion)) { panel = mode }
        if mode == .write { focused = true }
    }

    /// The full panel (#229): its head (the formatting toolbar, Write and Preview, Collapse), the
    /// field or the draft as its message will read, and its foot (attach, the send keys, Send),
    /// three quarters of the pane tall, leaving the header and three lines above it.
    private func fullPanel(_ mode: ComposerPanel.Mode) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s1) {
                Picker("Mode", selection: Binding(get: { mode }, set: open)) {
                    Text("Write").tag(ComposerPanel.Mode.write)
                    Text("Preview").tag(ComposerPanel.Mode.preview)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer(minLength: 0)
                Button("Collapse Composer", systemImage: "arrow.down.right.and.arrow.up.left") {
                    withAnimation(Motion.fast(reduceMotion)) { panel = nil }
                    focused = true
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(Palette.inkMuted)
                .touchTarget()
                .keyboardShortcut(.cancelAction)
            }
            // On its own row, so a phone's width holds every button.
            if mode == .write {
                ScrollView(.horizontal, showsIndicators: false) {
                    FormatToolbar { format($0) }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Divider().overlay(Palette.line)
            Group {
                if mode == .preview {
                    ScrollView {
                        MessageBlocksView(blocks: MessageText.markdown(draft.field.text, emoji: session.emojiCatalog),
                                          catalog: session.emojiCatalog, role: .body, gate: session.mediaGate, settings: session.mediaSettings)
                            .environment(\.textFace, .chat)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Tokens.Space.s2)
                    }
                    .accessibilityLabel("Preview of your message")
                } else {
                    TextEditor(text: $draft.field.text, selection: $selection)
                        .apText(.field)
                        .foregroundStyle(Palette.ink)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .disabled(!canWrite)
                        .accessibilityLabel("Message")
                        .onKeyPress(.return, phases: .down) { press in
                            // Return starts a line here; ⌘Return sends.
                            guard press.modifiers.contains(.command) else { return use(.enter) ? .handled : .ignored }
                            send()
                            return .handled
                        }
                        .onKeyPress(keys: [.upArrow, .downArrow, .tab, .escape], phases: .down) { press in
                            let key: SuggestionCursor.Key = switch press.key {
                            case .upArrow: .up
                            case .downArrow: .down
                            case .tab: .tab
                            default: .escape
                            }
                            if use(key) { return .handled }
                            if press.key == .escape { panel = nil; return .handled }
                            return .ignored
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: Tokens.Space.s2) {
                attachButton
                Spacer(minLength: 0)
                if sizeClass == .regular {
                    Text("⌘↩ to send").apText(.sm).foregroundStyle(Palette.inkMuted).accessibilityHidden(true)
                }
                counter
                sendButton
            }
        }
        .frame(height: panelHeight)
    }

    /// Three quarters of the pane, but never so tall the header and three lines don't fit above it.
    private var panelHeight: CGFloat {
        guard paneHeight > 0 else { return 320 }
        return max(160, min(paneHeight * 0.75, paneHeight - 3 * Tokens.Leading.body - 40))
    }

    /// A toolbar button's change, made to the draft at its selection.
    private func format(_ change: (TextEdit) -> TextEdit) {
        let text = draft.field.text
        var start = text.utf16.count, end = start
        if case .selection(let range)? = selection?.indices {
            start = range.lowerBound.utf16Offset(in: text)
            end = range.upperBound.utf16Offset(in: text)
        }
        apply(change(TextEdit(text: text, start: start, end: end)))
        focused = true
    }

    private var attachMenu: some View {
        Menu {
            Section {
                Button(offer.videos ? "Photo Library" : "Photos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
                    .disabled(!offer.images && !offer.videos)
                if CameraPicker.isAvailable {
                    Button(offer.videos ? "Take Photo or Video" : "Take Photo", systemImage: "camera") { usingCamera = true }
                        .disabled(!offer.images && !offer.videos)
                }
                Button("Choose File", systemImage: "doc") { importingFiles = true }
                    .disabled(offer.contentTypes.isEmpty)
                Button("Record Voice Note", systemImage: "mic") {
                    recorder.onLimit = { clip in attach(contentType: "audio/mp4") { clip } }
                    Task { await recorder.start(maxBytes: audioLimit) }
                }
                .disabled(!takesVoiceNotes)
                let pasted = pastedFiles
                if !pasted.isEmpty {
                    // Files copied in Files or another app, of a kind the server takes (#49).
                    Button(pasted.count == 1 ? "Paste File" : "Paste \(pasted.count) Files", systemImage: "doc.on.clipboard") { paste(pasted) }
                } else if UIPasteboard.general.hasImages {
                    Button("Paste Image", systemImage: "doc.on.clipboard") { pasteImages() }
                        .disabled(!offer.images)
                }
            } header: {
                if let summary = offer.summary { Text(summary) }
            }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.inkMuted)
                .frame(width: Tokens.Control.md, height: Tokens.Control.md)
                .background(Palette.hover, in: Circle())
                .touchTarget()
        }
        .accessibilityLabel("Attach")
        .disabled(!canWrite)
    }

    /// The field's box: its top corners square while the tab sits on its top edge.
    private var fieldShape: UnevenRoundedRectangle {
        let top = draft.field.mode == .new ? Tokens.Radius.lg : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: Tokens.Radius.lg, bottomTrailingRadius: Tokens.Radius.lg, topTrailingRadius: top)
    }

    /// The reply or the edit as a tab on the field's top edge, as apron-web's (#366, #368): one
    /// line, its border running on into the field's and lit with it. A reply shows its icon,
    /// "Replying to" (left to the icon where it is narrow), the sender's face and name and their
    /// text cut short; an edit, a pencil and "Editing message". × cancels either, the draft kept.
    private func tabView(_ tab: ComposerTab) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: Tokens.Radius.lg, topTrailingRadius: Tokens.Radius.lg)
        return HStack(spacing: Tokens.Space.s2) {
            HStack(spacing: Tokens.Space.s1 + 2) {
                Image(systemName: tab == .editing ? "pencil" : "arrowshape.turn.up.left")
                switch tab {
                case .reply(let userID, let name, let snippet):
                    if sizeClass == .regular { Text("Replying to") }
                    Avatar(name: name, userID: userID, size: .xs, image: session.avatarURL(of: userID))
                    Text(TextDirection.isolated(name)).fontWeight(.semibold).foregroundStyle(Palette.ink).layoutPriority(1)
                    Text(TextDirection.isolated(snippet))
                case .replyToUnloaded:
                    Text("Replying to a message")
                case .editing:
                    Text("Editing message")
                }
            }
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { if let target = draft.field.replyTo ?? draft.field.editing?.messageID { onJump?(target) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Shows the message")
            Spacer(minLength: 0)
            Button(tab == .editing ? "Cancel Edit" : "Cancel Reply", systemImage: "xmark") {
                if draft.field.isEdit { draft = ComposerDraft() } else { draft.field.mode = .new }
            }
            .labelStyle(.iconOnly)
            .touchTarget()
            .keyboardShortcut(.cancelAction)
        }
        .apText(.ui)
        .foregroundStyle(Palette.inkMuted)
        .padding(.leading, Tokens.Space.s3)
        .background(Palette.hover, in: shape)
        .overlay(shape.stroke(focused ? Palette.accent : Palette.lineStrong))
        .opacity(canWrite ? 1 : Tokens.Opacity.disabled)
        .padding(.horizontal, Tokens.Space.s4)
        .padding(.top, Tokens.Space.s2)
    }

    private var canAttach: Bool { session.canAttach && !draft.field.isEdit && !live }

    /// Whether the draft's links show previews: not for a command, an edit, or while it can't write.
    private var previewsShown: Bool {
        canWrite && !live && !draft.field.isEdit && !ServerSession.Draft(text: draft.field.text, commands: session.server?.has("command") == true).isCommand
    }

    /// The `link` embeds the draft goes out with (`submit` builds them the same way).
    private var linkPreviews: [Embed] {
        previewsShown ? session.linkPreviews.embeds(in: draft.field.text, dismissed: draft.dismissedPreviews) : []
    }

    private var offer: UploadOffer { UploadOffer(session.mediaLimits?.upload) }

    private var textLimit: TextLimit { TextLimit(draft.field.text) }

    /// Voice notes go as `audio/mp4`; a server that states its media must take it.
    private var takesVoiceNotes: Bool {
        MediaLimits.verdict(for: "audio/mp4", in: session.mediaLimits?.upload) != .refused
    }

    private var audioLimit: Int? {
        if case .allowed(let limits) = MediaLimits.verdict(for: "audio/mp4", in: session.mediaLimits?.upload) { return limits.maxBytes }
        return nil
    }

    /// Adds a tile at once, then fits the file to the server. One that can't be sent comes off
    /// again with the reason.
    private func attach(contentType: String?, _ source: @escaping () async throws -> URL) {
        let item = StagedFile(name: "Preparing", phase: .preparing)
        draft.files.append(item)
        let limits = session.mediaLimits?.upload
        Task {
            do {
                let url = try await source()
                rename(item.id, to: url.lastPathComponent)
                let attachment = try await AttachmentStaging.prepare(url, name: url.lastPathComponent, contentType: contentType, limits: limits, into: staging)
                guard let index = draft.files.firstIndex(where: { $0.id == item.id }) else { return }
                draft.files[index].phase = .ready(attachment)
            } catch {
                let name = draft.files.first { $0.id == item.id }?.name
                draft.files.removeAll { $0.id == item.id }
                onProblem([name, errorText(error)].compactMap { $0 }.joined(separator: ": "))
            }
        }
    }

    private func rename(_ id: UUID, to name: String) {
        if let index = draft.files.firstIndex(where: { $0.id == id }) { draft.files[index].name = name }
    }

    /// What the pasteboard holds as files: an item with a name of its own (copied in Files or
    /// another app), with a type the server takes, and the type to read it as. Copied text and
    /// links go into the field, as they always do.
    private var pastedFiles: [(provider: NSItemProvider, type: UTType)] {
        UIPasteboard.general.itemProviders.compactMap { provider in
            guard provider.suggestedName != nil else { return nil }
            let type = provider.registeredContentTypes.first { type in
                type.conforms(to: .data) && offer.contentTypes.contains { type.conforms(to: $0) }
            }
            return type.map { (provider, $0) }
        }
    }

    /// Stages each pasted file under its own name, as Choose File does.
    private func paste(_ files: [(provider: NSItemProvider, type: UTType)]) {
        for (provider, type) in files {
            attach(contentType: nil) {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, any Error>) in
                    _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
                        guard let url else { return done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                        do {
                            var name = provider.suggestedName ?? url.lastPathComponent
                            if (name as NSString).pathExtension.isEmpty, let ext = type.preferredFilenameExtension { name += ".\(ext)" }
                            let copy = try AttachmentStaging.importFolder().appending(path: name)
                            try? FileManager.default.removeItem(at: copy)
                            try FileManager.default.copyItem(at: url, to: copy)
                            done.resume(returning: copy)
                        } catch {
                            done.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    /// Pasted images, as PNG; the preparer turns a large one into JPEG.
    private func pasteImages() {
        for (index, image) in (UIPasteboard.general.images ?? []).enumerated() {
            attach(contentType: "image/png") {
                guard let data = image.pngData() else { throw CocoaError(.fileReadUnknown) }
                let file = try AttachmentStaging.importFolder().appending(path: index == 0 ? "Pasted Image.png" : "Pasted Image \(index + 1).png")
                try data.write(to: file)
                return file
            }
        }
    }

    private var placeholder: String {
        switch session.status {
        case .signedOut, .stopped: "Sign in to send"
        default: "Message \(session.title(of: roomID))"
        }
    }

    private var canWrite: Bool {
        switch session.status {
        case .signedOut, .stopped: false
        default: true
        }
    }

    private var canSend: Bool {
        if live { return canWrite && !textLimit.isOver }
        return canWrite && draft.field.canSend(readyFiles: draft.files.compactMap(\.attachment).count,
                                        preparing: draft.files.contains { $0.attachment == nil })
    }

    private var typingCommand: Bool {
        if case .command = draft.field.query { return true }
        return false
    }

    private var typingEmoji: Bool {
        if case .emoji = draft.field.argumentQuery { return true }
        return false
    }

    /// The list above the field, unless Escape put it away at this text.
    /// The live draft is no command, so it lists none.
    private var suggestions: DraftSuggestions? {
        guard cursor.shows(draft.field.text),
              let list = session.suggestions(for: draft.field, in: roomID, files: !draft.files.isEmpty) else { return nil }
        if live, case .commands = list { return nil }
        return list
    }

    /// The command whose arguments are being typed, for its card: once its name is typed and no
    /// list shows, as apron-web's CommandCard.
    private var namedCommand: ServerCommand? {
        guard isCommand, suggestions == nil, cursor.shows(draft.field.text) else { return nil }
        return CommandOffer.named(in: draft.field.text, commands: session.offeredCommands)
    }

    /// A key pressed while a list shows, as the web's AutocompletePicker: whether the list took it.
    /// Return sends a command whose name is already typed whole, rather than pick it again.
    private func use(_ key: SuggestionCursor.Key) -> Bool {
        guard let list = suggestions else { return false }
        if key == .enter, case .commands = list,
           session.offeredCommands.contains(where: { "/" + $0.name == draft.field.text.trimmingCharacters(in: .whitespaces) }) { return false }
        switch cursor.press(key, count: list.count, text: draft.field.text) {
        case .ignored: return false
        case .moved, .dismissed: return true
        case .pick(let index):
            pick(index, of: list)
            return true
        }
    }

    /// Puts the row at `index` in place of what is typed, by touch or key.
    private func pick(_ index: Int, of list: DraftSuggestions) {
        switch list {
        case .commands(let found):
            guard index < found.count else { return showsReference = true }
            draft.field.insert(found[index].command)
            focused = true
        case .mentions(let found):
            switch found[index] {
            case .person(let person): draft.field.insert(mention: person.userID, named: session.displayName(for: person))
            case .role(let role): draft.field.insert(role: role.role)
            }
        case .emoji(let found): draft.field.insert(found[index])
        case .rooms(let found): draft.field.insert(room: found[index].id)
        }
    }

    /// Puts a formatting or list change in the field: its text, then its selection.
    private func apply(_ edit: TextEdit) {
        draft.field.text = edit.text
        let text = edit.text
        let start = String.Index(utf16Offset: edit.start, in: text), end = String.Index(utf16Offset: edit.end, in: text)
        selection = edit.isCaret ? TextSelection(insertionPoint: start) : TextSelection(range: start ..< end)
    }

    private func send() {
        if session.composerWait(withFiles: !draft.files.isEmpty) != nil { return onHeld() }
        guard canSend else { return }
        if isCommand, session.opensReference(draft.field.text) {
            // `/help` alone opens the reference in place of the server's notice, and asks for the list anew.
            draft.field.text = ""
            showsReference = true
            Task { await session.loadCommands(in: roomID, again: true) }
            return
        }
        onSend(draft)
    }
}

/// apron-web's Live tag: the composer's draft is a message others already see, so the tag says so
/// with a dot that blinks unless Reduce Motion is on, accent on accent-soft.
struct LiveTag: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Tokens.Space.s1) {
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate) % 2 == 0
                Circle().fill(Palette.accent).frame(width: 6, height: 6).opacity(on ? 1 : 0)
            }
            .frame(width: 6, height: 6)
            Text("Live").apText(.ui, .medium).foregroundStyle(Palette.accent)
        }
        .padding(.horizontal, Tokens.Space.s2)
        .frame(minHeight: Tokens.Control.md)
        .background(Palette.accentSoft, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live")
    }
}

/// The composer's `#` list, styled as the mention list: each room's or thread's title, a lock
/// when private, and its `#room_id`. Picking one puts `#room_id` in the draft.
struct RoomSuggestions: View {
    let rooms: [RoomSuggestion]
    let rows: SuggestionRows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                Button { rows.pick(index) } label: {
                    HStack(spacing: Tokens.Space.s2) {
                        Image(systemName: room.isThread ? "text.bubble" : "number")
                            .foregroundStyle(Palette.inkMuted)
                            .frame(width: Tokens.AvatarSize.sm)
                        if room.isPrivate { Lock(tint: Palette.private) }
                        Text(TextDirection.isolated(room.title)).apText(.field, .semibold).foregroundStyle(Palette.ink).lineLimit(1)
                        Text("#" + room.id).apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Tokens.Space.s2)
                    .frame(minHeight: Tokens.Size.touchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .suggestionRow(index, of: rows)
                .accessibilityLabel("\(room.isThread ? "Thread" : "Room") \(room.title)\(room.isPrivate ? ", private" : "")")
                .accessibilityHint("Links it in your message")
            }
        }
        .padding(Tokens.Space.s1)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.line))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
    }
}

/// The web's MentionPicker: a raised list above the composer, each person with their face,
/// name and `@user_id`, and each role with a group glyph on denim-soft, `@role` and how many
/// people it mentions.
struct MentionPicker: View {
    let session: ServerSession
    let items: [MentionSuggestion]
    let rows: SuggestionRows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                Button { rows.pick(index) } label: {
                    HStack(spacing: Tokens.Space.s2) {
                        switch item {
                        case .person(let person):
                            let name = session.displayName(for: person)
                            Avatar(name: name, userID: person.userID, presence: session.presence(of: person.userID), size: .sm,
                                   image: session.avatarURL(of: person.userID))
                            Text(name).apText(.field, .semibold).foregroundStyle(Palette.ink)
                            Text("@" + person.userID).apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit(1)
                        case .role(let role):
                            Image(systemName: "person.2.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Palette.denim)
                                .frame(width: Tokens.AvatarSize.sm, height: Tokens.AvatarSize.sm)
                                .background(Palette.denimSoft, in: RoundedRectangle(cornerRadius: Tokens.Radius.sm))
                            Text("@" + role.role).apText(.field, .semibold).foregroundStyle(Palette.ink)
                            Text(Self.reach(role)).apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Tokens.Space.s2)
                    .frame(minHeight: Tokens.Size.touchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .suggestionRow(index, of: rows)
                .accessibilityLabel(label(item))
            }
        }
        .padding(Tokens.Space.s1)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.line))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
    }

    /// "1 person" or "3 people", as the web's picker row.
    static func reach(_ role: RoleSuggestion) -> String {
        role.members.count == 1 ? "1 person" : "\(role.members.count) people"
    }

    private func label(_ item: MentionSuggestion) -> String {
        switch item {
        case .person(let person): "Mention \(session.displayName(for: person))"
        case .role(let role): "Mention everyone with the role \(role.role), \(Self.reach(role))"
        }
    }
}

/// The command list above the composer, styled as the mention and `:` lists: each command's usage, the words
/// of its forms, what it does and what it requires, scrolling past five rows, then Browse all commands.
struct CommandSuggestions: View {
    let rows: [CommandRow]
    let list: SuggestionRows
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // By usage: a list read from `/help` can name one command twice, with two hints.
                    ForEach(Array(rows.enumerated()), id: \.element.command.usage) { index, row in
                        Button { list.pick(index) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Tokens.Space.s2) {
                                    Text(row.command.usage).apText(.ui, .semibold, mono: true).foregroundStyle(Palette.ink)
                                    if !row.forms.isEmpty {
                                        Text(row.forms.joined(separator: " · ")).apText(.sm, mono: true).foregroundStyle(Palette.inkMuted)
                                    }
                                }
                                .lineLimit(1)
                                CommandDetails(command: row.command, lines: 2)
                            }
                            .padding(.horizontal, Tokens.Space.s2)
                            .padding(.vertical, Tokens.Space.s1)
                            .frame(maxWidth: .infinity, minHeight: Tokens.Size.touchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .suggestionRow(index, of: list)
                        .id(index)
                        .accessibilityLabel(row.command.usage)
                        .accessibilityHint(CommandDetails.spoken(row.command))
                    }
                    Button { list.pick(rows.count) } label: {
                        Label("Browse all commands", systemImage: "list.bullet")
                            .apText(.ui)
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, Tokens.Space.s2)
                            .frame(maxWidth: .infinity, minHeight: Tokens.Size.touchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .suggestionRow(rows.count, of: list)
                    .id(rows.count)
                }
                .padding(Tokens.Space.s1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .onChange(of: list.highlighted) { scroller.scrollTo(list.highlighted) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, Tokens.Size.touchTarget * 5.5))
        .frame(maxWidth: 480, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.line))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
    }
}

/// What a command does, then "In this room" and its Required label, as apron-web's CommandEntry.
struct CommandDetails: View {
    let command: ServerCommand
    var lines: Int? = nil

    var body: some View {
        if let description = command.description {
            Text(description).apText(.sm).foregroundStyle(Palette.inkMuted).lineLimit(lines)
        }
        let notes = [command.actsInRoom ? "In this room" : nil, command.requiredLabel].compactMap { $0 }
        if !notes.isEmpty {
            Text(notes.joined(separator: " · ")).apText(.sm, .medium).foregroundStyle(Palette.inkMuted)
        }
    }

    static func spoken(_ command: ServerCommand) -> String {
        [command.description, command.actsInRoom ? "In this room" : nil, command.requiredLabel].compactMap { $0 }.joined(separator: ". ")
    }
}

/// The command whose arguments are being typed, above the composer: it only informs, so the keys stay the
/// field's and Return sends, as apron-web's CommandCard.
struct CommandCard: View {
    let command: ServerCommand

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(command.usage).apText(.ui, .semibold, mono: true).foregroundStyle(Palette.ink).lineLimit(1)
            CommandDetails(command: command, lines: 3)
        }
        .padding(.horizontal, Tokens.Space.s3)
        .padding(.vertical, Tokens.Space.s2)
        .frame(maxWidth: 480, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.line))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// What every list above the composer shares, as the web's AutocompletePicker: the highlighted
/// row (`SuggestionCursor`) on the hover ground, with a Tab key on it where a hardware keyboard
/// is likely (regular width); the pointer over a row highlights it; a tap or a key picks one.
struct SuggestionRows {
    let highlighted: Int
    let showsKey: Bool
    let hover: (Int) -> Void
    let pick: (Int) -> Void
}

extension View {
    func suggestionRow(_ index: Int, of rows: SuggestionRows) -> some View {
        let active = index == rows.highlighted
        return self
            .overlay(alignment: .trailing) {
                if active, rows.showsKey {
                    Text("Tab")
                        .apText(.xs)
                        .foregroundStyle(Palette.inkMuted)
                        .padding(.horizontal, Tokens.Space.s1)
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.sm).strokeBorder(Palette.lineStrong))
                        .padding(.trailing, Tokens.Space.s2)
                        .accessibilityHidden(true)
                }
            }
            .background(active ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.sm))
            .onHover { if $0 { rows.hover(index) } }
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The web's composer link previews: each card as the message will show it, side by side, with
/// an (x) that sends the message without it.
struct LinkPreviewTray: View {
    let previews: [Embed]
    let gate: MediaGate
    let settings: MediaSettings
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Tokens.Space.s3) {
                ForEach(previews, id: \.url) { embed in
                    EmbedCard(embed: embed, gate: gate, settings: settings)
                        .frame(width: 320, alignment: .leading)
                        .overlay(alignment: .topTrailing) {
                            Button("Remove preview", systemImage: "xmark") { embed.url.map { remove($0.absoluteString) } }
                                .labelStyle(.iconOnly)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Palette.inkMuted)
                                .frame(width: 24, height: 24)
                                .background(Palette.timeline, in: Circle())
                                .overlay(Circle().strokeBorder(Palette.lineStrong))
                                .frame(width: Tokens.Size.touchTarget, height: Tokens.Size.touchTarget)
                                .contentShape(Rectangle())
                                .offset(x: 10, y: -10)
                        }
                        .padding(.top, Tokens.Space.s1)
                        .padding(.trailing, Tokens.Space.s1)
                }
            }
            .padding(.horizontal, Tokens.Space.s4)
            .padding(.top, Tokens.Space.s3)
            .padding(.bottom, Tokens.Space.s1)
        }
        .accessibilityLabel("Link previews to send")
    }
}

/// The composer's full panel (#229).
enum ComposerPanel {
    enum Mode: Hashable { case write, preview }
}

/// The full panel's formatting buttons (#229, #243): bold, italic, strikethrough and link; bulleted,
/// numbered and checklist, and quote; inline code and a code block. Each is a `MarkdownFormat`
/// change, off again when pressed a second time.
struct FormatToolbar: View {
    let apply: ((TextEdit) -> TextEdit) -> Void

    private struct Item: Identifiable {
        let label: String
        let symbol: String
        let change: (TextEdit) -> TextEdit
        var id: String { label }
    }

    private static let groups: [[Item]] = [
        [Item(label: "Bold", symbol: "bold") { MarkdownFormat.wrap($0, "**") },
         Item(label: "Italic", symbol: "italic") { MarkdownFormat.wrap($0, "*") },
         Item(label: "Strikethrough", symbol: "strikethrough") { MarkdownFormat.wrap($0, "~~") },
         Item(label: "Link", symbol: "link") { MarkdownFormat.link($0) }],
        [Item(label: "Bulleted List", symbol: "list.bullet") { MarkdownFormat.prefixLines($0, .bullet) },
         Item(label: "Numbered List", symbol: "list.number") { MarkdownFormat.prefixLines($0, .number) },
         Item(label: "Checklist", symbol: "checklist") { MarkdownFormat.prefixLines($0, .task) },
         Item(label: "Quote", symbol: "text.quote") { MarkdownFormat.prefixLines($0, .quote) }],
        [Item(label: "Code", symbol: "chevron.left.forwardslash.chevron.right") { MarkdownFormat.wrap($0, "`") },
         Item(label: "Code Block", symbol: "curlybraces") { MarkdownFormat.codeBlock($0) }],
    ]

    var body: some View {
        HStack(spacing: Tokens.Space.s1) {
            ForEach(Self.groups.indices, id: \.self) { index in
                if index > 0 { Divider().frame(height: Tokens.Control.sm) }
                ForEach(Self.groups[index]) { item in
                    Button(item.label, systemImage: item.symbol) { apply(item.change) }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Palette.inkMuted)
                        .frame(width: Tokens.Control.md, height: Tokens.Control.md)
                        .contentShape(Rectangle())
                        .frame(minHeight: Tokens.Size.touchTarget)
                }
            }
        }
    }
}
