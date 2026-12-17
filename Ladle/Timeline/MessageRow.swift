import ApronKit
import SwiftUI

/// The web's Message: an avatar in a 32 pt gutter, the sender and time, the reply it answers
/// above, the text, embeds, and reactions. A message that mentions you sits on accent-soft with
/// an accent bar, as the web marks it. One a link opened to is highlighted on `hover`, as the
/// web's `ap-msg-highlighted`. One with a reminder has an accent edge and says when it is due.
/// One `pulsing` because a mention of you just arrived rings once, as the web's `ap-msg-pinged`.
/// Where it meets the sender's next message that mentions you (`mentionJoin`, #210), the two are
/// one highlight: their corners there square and the bar running straight through.
struct MessageRow: View {
    let session: ServerSession
    let message: MessageSnapshot
    let continues: Bool
    /// The outbox item behind a message sent from this device (UX spec 4.2): dimmed with
    /// "Sending…", or "Not sent" with Retry and Delete, and its own files where the uploads are
    /// still pending. The same row from Send until the room leaves the screen.
    var pending: ServerSession.PendingMessage? = nil
    var highlighted = false
    /// The keyboard is on it (#219): a soft fill and an ink bar at its start, a mention keeping its tint.
    var keyed = false
    var pulsing = false
    var mentionJoin: MentionJoin = []
    var reminderDue: Date?
    var onClearReminder: () -> Void = {}
    var onReact: (String) -> Void = { _ in }
    var onAddReaction: () -> Void = {}
    /// Ticks a task list item of your own message (`ServerSession.toggleTask`).
    var onTask: (MessageTask) -> Void = { _ in }
    var onJump: (LogID) -> Void = { _ in }
    /// Opens the sender's profile card, from their avatar or name.
    var onProfile: () -> Void = {}
    /// Read receipts: the other members who read up to this message and no further.
    var seenBy: [Reader] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.fixedTypeSize) private var fixedTypeSize
    @Environment(\.liveSessions) private var liveSessions
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shotPins) private var shotPins

    var body: some View {
        let row = MessageRowModel(message, in: session, sessions: liveSessions.find, pending: pending)
        let name = row.name
        // At accessibility sizes the avatar gutter gives its width back to the text: a small face
        // rides in the name line instead.
        let compact = (fixedTypeSize ?? typeSize).isAccessibilitySize
        VStack(alignment: .leading, spacing: 0) {
            if let reminderDue {
                ReminderBadge(due: reminderDue, clear: onClearReminder)
                    .padding(.leading, compact ? 0 : Tokens.AvatarSize.md + Tokens.Space.s3)
            }
            if let target = message.replyTo {
                ReplyQuote(session: session, target: target, onJump: onJump)
                    .padding(.leading, compact ? 0 : Tokens.AvatarSize.md + Tokens.Space.s3 - Tokens.Space.s1)
            }
            HStack(alignment: .top, spacing: Tokens.Space.s3) {
                if compact {
                    EmptyView()
                } else if continues {
                    Color.clear.frame(width: Tokens.AvatarSize.md, height: 1)
                } else {
                    Button(action: onProfile) {
                        Avatar(name: name, userID: message.from.userID, image: session.avatarURL(of: message.from.userID))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if !continues {
                        HStack(alignment: .center, spacing: Tokens.Space.s2) {
                            if compact {
                                Button(action: onProfile) {
                                    Avatar(name: name, userID: message.from.userID, size: .sm, image: session.avatarURL(of: message.from.userID))
                                }
                                .buttonStyle(.plain)
                            }
                            head(row)
                        }
                    }
                    content(row)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !seenBy.isEmpty {
                    ReadReceipts(session: session, readers: seenBy).padding(.top, continues ? 2 : 4)
                }
            }
        }
        .padding(.vertical, Tokens.Space.s1)
        .padding(.horizontal, Tokens.Space.s2)
        .opacity(pending?.state == .sending ? Tokens.Opacity.dim : 1)
        .background(highlighted ? Palette.hover : row.mentionsYou ? Palette.accentSoft : keyed ? Palette.hoverSoft : .clear, in: ground)
        .overlay {
            if reminderDue != nil {
                RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.accent, lineWidth: 1.5).accessibilityHidden(true)
            }
        }
        .overlay {
            if row.mentionsYou, shotPins.pulse != nil || (pulsing && Motion.medium(reduceMotion) != nil) {
                PulseRing(frozen: shotPins.pulse)
            }
        }
        .overlay(alignment: .leading) {
            if row.mentionsYou || keyed {
                bar.fill(keyed ? Palette.inkMuted : Palette.accent).frame(width: 3)
                    .padding(.top, mentionJoin.contains(.above) ? 0 : Tokens.Space.s1)
                    .padding(.bottom, mentionJoin.contains(.below) ? 0 : Tokens.Space.s1)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.spoken(reminderDue: reminderDue, now: .now, liveLine: row.liveLine) + (seenBy.isEmpty ? "" : ", " + SeenBy.words(seenBy.map(\.name))))
        .accessibilityAction(named: "\(name)’s Profile", onProfile)
        .task(id: session.server?.emojiCatalogURL) {
            if session.needsEmojiCatalog(message) { await session.loadEmojiCatalog() }
        }
        .task(id: row.liveAppend.map(ObjectIdentifier.init)) {
            if let live = row.liveAppend { await session.follow(live) }
        }
    }

    /// The row's ground, square where it joins the next or the last.
    private var ground: UnevenRoundedRectangle {
        let top = mentionJoin.contains(.above) ? 0 : Tokens.Radius.md
        let bottom = mentionJoin.contains(.below) ? 0 : Tokens.Radius.md
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
    }

    /// The mention's accent bar, its ends round unless it runs on into a joined row.
    private var bar: UnevenRoundedRectangle {
        let top: CGFloat = mentionJoin.contains(.above) ? 0 : 1.5
        let bottom: CGFloat = mentionJoin.contains(.below) ? 0 : 1.5
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
    }

    private func head(_ row: MessageRowModel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s2) {
            Button(action: onProfile) {
                Text(row.name).apText(.body, .semibold).foregroundStyle(Palette.ink).lineLimit(1)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            if !row.roles.isEmpty {
                RoleBadges(roles: row.roles).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            HStack(spacing: Tokens.Space.s2) {
                Text(message.date, format: .dateTime.hour().minute())
                if let by = row.editedBy, let user = UserObject(["user_id": .string(by)]) {
                    // Who else saved its text (`ext:editors`), so it doesn't read as the sender's words.
                    Text("edited by \(TextDirection.isolated(session.displayName(for: user)))")
                } else if message.isEdited {
                    Text("edited")
                }
            }
            .apText(.sm)
            .monospacedDigit()
            .foregroundStyle(Palette.inkMuted)
        }
    }

    @ViewBuilder
    private func content(_ row: MessageRowModel) -> some View {
        if !row.blocks.isEmpty {
            MessageBlocksView(blocks: row.blocks, catalog: session.emojiCatalog, gate: session.mediaGate, settings: session.mediaSettings,
                              onTask: pending == nil && session.mayCheckTasks(message) ? onTask : nil)
                .apText(.body)
                .environment(\.textFace, .chat)
                .foregroundStyle(Palette.ink)
                .tint(Palette.denim)
                .fixedSize(horizontal: false, vertical: true)
                .written(in: TextDirection(of: message.plainText.isEmpty ? row.liveAppend?.text ?? "" : message.plainText))
        }
        if let line = row.liveLine {
            Text(line).apText(.sm, italic: true).foregroundStyle(Palette.inkMuted)
                .padding(.top, Tokens.Space.s1)
        }
        if let room = message.prevRoomID {
            Text("Moved from \(Text(TextDirection.isolated(session.title(of: room))).foregroundStyle(Palette.denim))")
                .apText(.sm, italic: true).foregroundStyle(Palette.inkMuted)
                .padding(.top, Tokens.Space.s1)
        }
        if !row.cards.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                ForEach(row.cards) { card in
                    PlaceCardView(card: card) { card.link.webURL.map { openURL($0) } }
                }
            }
            .padding(.top, Tokens.Space.s2)
        }
        if !row.embeds.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                ForEach(row.embeds, id: \.index) { index, embed in
                    let view = EmbedView(session: session, embed: embed, mediaID: MediaItem.id(message, index), local: row.localFiles[index])
                    if let unfurl = row.unfurl, index == row.unfurledEmbed {
                        FetchedLinkCard(url: unfurl) { view }
                    } else {
                        view
                    }
                }
            }
            .padding(.top, Tokens.Space.s2)
        }
        if let unfurl = row.unfurl, row.unfurledEmbed == nil {
            FetchedLinkCard(url: unfurl, inset: Tokens.Space.s2) { EmptyView() }
        }
        if case let chips = session.reactionChips(on: message), !chips.isEmpty {
            ReactionBar(session: session, chips: chips, onReact: onReact, onAdd: onAddReaction)
                .padding(.top, Tokens.Space.s1)
        }
        if let line = row.statusLine, let pending {
            let failed = if case .failed = pending.state { true } else { false }
            Label(line, systemImage: failed ? "exclamationmark.circle" : "clock")
                .apText(.sm).foregroundStyle(failed ? Palette.danger : Palette.inkMuted)
                .padding(.top, Tokens.Space.s1)
            if failed {
                HStack(spacing: Tokens.Space.s2) {
                    Button("Retry") { session.retry(pending.id) }.buttonStyle(GhostButtonStyle(tone: Palette.accent))
                    Button("Delete", role: .destructive) { session.discard(pending.id) }.buttonStyle(GhostButtonStyle(tone: Palette.danger))
                }
            }
        }
    }
}

/// Rendered text (`MessageText.blocks`) with its chips drawn as the web's: a room
/// (`RoomReferenceKey`) and a mention (`MentionKey`) in denim on denim-soft, a mention of you in
/// on-accent on accent, and a role (`RoleMentionKey`) in denim on denim-soft with a dotted denim
/// rule under it in place of the web's ring, which a run of `Text` cannot draw: it opens nothing.
/// An Apron link drawn as a chip (`LinkChipKey`) is denim, its detail lighter, and one to another
/// server ink, its detail muted; `LinkChipText` adds the icon and `ChipRenderer` the ground.
/// A mention gets only its ink here; `MentionChipText` pads it and `ChipRenderer` draws its ground.
func styled(_ text: AttributedString) -> AttributedString {
    var out = text
    for run in out.runs {
        guard let part = run[LinkChipKey.self] else { continue }
        let elsewhere = part.chip.kind == .elsewhere
        let ink = elsewhere ? Palette.ink : Palette.denim
        out[run.range].foregroundColor = part.isDetail ? (elsewhere ? Palette.inkMuted : ink.opacity(Tokens.Opacity.dim)) : ink
        out[run.range].inlinePresentationIntent = part.isDetail ? nil : .stronglyEmphasized
    }
    for run in out.runs where run[RoleMentionKey.self] != nil {
        out[run.range].backgroundColor = Palette.denimSoft
        out[run.range].foregroundColor = Palette.denim
        out[run.range].inlinePresentationIntent = .stronglyEmphasized
        out[run.range].underlineStyle = Text.LineStyle(pattern: .dot, color: Palette.denim.opacity(0.45))
    }
    for run in out.runs where run[RoomReferenceKey.self] != nil {
        out[run.range].backgroundColor = Palette.denimSoft
        out[run.range].foregroundColor = Palette.denim
        out[run.range].inlinePresentationIntent = .stronglyEmphasized
    }
    for run in out.runs {
        guard let chip = run[MentionKey.self] else { continue }
        out[run.range].foregroundColor = chip.isYou ? Palette.onAccent : Palette.denim
        out[run.range].inlinePresentationIntent = .stronglyEmphasized
    }
    return out
}

/// A one-line preview of a body inside a control (a reply quote, a room or thread row): its
/// first line as plain text (`MessageText.snippet`, so markdown shows without its syntax), with
/// no links, so a tap goes to the control and the line keeps its color, isolated from the words
/// around it (§3.5.2). A message with no text reads as its embeds (`MessageText.embedsLabel`).
func previewText(_ body: JSONValue?) -> AttributedString {
    let snippet = MessageText.snippet(body)
    return AttributedString("\u{2068}" + (snippet.isEmpty ? MessageText.embedsLabel(body) ?? "" : snippet) + "\u{2069}")
}

extension View {
    /// Lays out a block of what someone wrote in its own direction (§3.5.2): a paragraph written
    /// against the app's direction starts at its own side.
    func written(in direction: TextDirection?) -> some View {
        modifier(WrittenDirection(direction: direction))
    }
}

private struct WrittenDirection: ViewModifier {
    let direction: TextDirection?
    @Environment(\.layoutDirection) private var layout

    func body(content: Content) -> some View {
        let against = direction.map { ($0 == .rightToLeft) != (layout == .rightToLeft) } ?? false
        content
            .multilineTextAlignment(against ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: against ? .trailing : .leading)
    }
}

/// The web's ReplyPreview: a bent line, the quoted sender's face and name, and one line of their
/// text. Tapping it jumps to the message. A target this client does not have, or one deleted
/// since, says so and leaves out who wrote it, as the timeline leaves the message out.
struct ReplyQuote: View {
    let session: ServerSession
    let target: LogID
    var onJump: (LogID) -> Void = { _ in }

    var body: some View {
        let stored = session.store.message(target)
        let quoted = stored?.isTombstone == true ? nil : stored
        let missing = stored == nil ? "Message unavailable" : "Original message deleted"
        Button { onJump(target) } label: {
            HStack(spacing: Tokens.Space.s1) {
                Image(systemName: "arrow.turn.up.right").imageScale(.small).foregroundStyle(Palette.lineStrong)
                    .scaleEffect(x: -1)
                if let quoted {
                    Avatar(name: session.displayName(for: quoted.from), userID: quoted.from.userID, size: .xs,
                           image: session.avatarURL(of: quoted.from.userID))
                    Text(session.displayName(for: quoted.from)).fontWeight(.medium).foregroundStyle(Palette.ink)
                    Text(previewText(quoted.body)).lineLimit(1)
                } else {
                    Text(missing).apText(.ui, italic: true)
                }
            }
            .apText(.ui)
            .foregroundStyle(Palette.inkMuted)
            .frame(minHeight: Tokens.Size.touchTarget * 0.6, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(quoted == nil)
        .accessibilityLabel("In reply to " + (quoted.map { session.displayName(for: $0.from) } ?? missing.lowercased()))
        .accessibilityHint(quoted == nil ? "" : "Shows the message")
    }
}

/// The web's ReactionBar: chips as rounded boxes (#248), yours on accent-soft with an accent edge. Each chip takes
/// a 44 pt target. A long press lists who reacted, under what the sender says the reaction means. A suggestion
/// nobody has made (`ext:suggest_reactions`) is bare and faded at 0, first with the other suggestions.
struct ReactionBar: View {
    let session: ServerSession
    let chips: [ReactionChip]
    let onReact: (String) -> Void
    let onAdd: () -> Void

    var body: some View {
        FlowLayout(spacing: Tokens.Space.s1) {
            ForEach(chips, id: \.key) { reaction in
                let mine = session.you.map { reaction.userIDs.contains($0.userID) } ?? false
                let names = reaction.userIDs.map { session.users.user($0).flatMap(UserObject.init).map(session.displayName(for:)) ?? $0 }
                let entry = ReactionEntry.label(reaction.emoji, catalog: session.emojiCatalog)
                Button { onReact(reaction.emoji) } label: {
                    chip(mine: mine, unmade: reaction.isUnmade) {
                        ReactionGlyph(entry: reaction.emoji, catalog: session.emojiCatalog)
                        Text("\(reaction.count)").monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .disabled(!session.mayWrite)
                .contextMenu {
                    if let meaning = reaction.label { Text(meaning) }
                    if !names.isEmpty { Section("\(entry) from") { ForEach(names, id: \.self) { Text($0) } } }
                }
                .accessibilityLabel(spoken(entry, reaction, names))
                .accessibilityAddTraits(mine ? .isSelected : [])
                .accessibilityHint(mine ? "Removes your reaction" : "Adds your reaction")
            }
            if session.server?.has("reactions") == true, session.mayWrite {
                Button(action: onAdd) {
                    chip(mine: false, unmade: false) { Image(systemName: "face.smiling").imageScale(.small) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add a reaction")
            }
        }
    }

    private func spoken(_ entry: String, _ reaction: ReactionChip, _ names: [String]) -> String {
        let who = reaction.isUnmade ? "suggested, no reactions yet" : names.joined(separator: ", ")
        return [entry, reaction.label, who].compactMap { $0 }.joined(separator: ", ")
    }

    private func chip<Label: View>(mine: Bool, unmade: Bool, @ViewBuilder _ label: () -> Label) -> some View {
        HStack(spacing: Tokens.Space.s1) { label() }
            .apText(.ui)
            .foregroundStyle(mine ? Palette.ink : Palette.inkMuted)
            .padding(.horizontal, Tokens.Space.s2)
            .frame(height: Tokens.Size.chipH)
            .background(unmade ? Color.clear : mine ? Palette.accentSoft : Palette.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(unmade ? Color.clear : mine ? Palette.accent : Palette.line))
            .opacity(unmade ? Tokens.Opacity.dim : 1)
            .padding(.vertical, (Tokens.Size.touchTarget - Tokens.Size.chipH) / 2)
            .contentShape(Rectangle())
    }
}

/// Lays out children in rows, wrapping as the web's reaction bar does.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in rows(bounds.width, subviews).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (points, CGSize(width: widest, height: y + rowHeight))
    }
}
