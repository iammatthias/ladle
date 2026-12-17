import ApronKit
import SwiftUI

/// apron-web's command reference (#298): every command, by who may use it, then Ladle's own. `/help` alone opens
/// it where the server lists its commands, and so does Browse all commands. Tapping a command puts `/name ` in
/// the composer, keeping its reply and files.
struct CommandReferenceSheet: View {
    let session: ServerSession
    /// Where a list asked for from here is asked (`/help` needs a room without `ext:command_list`).
    let roomID: String
    let onUse: (ServerCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if session.commandListFailed {
                    Text(session.commands == nil ? "The server's commands couldn't be loaded." : "This list may be out of date: the server's commands couldn't be loaded again.")
                        .apText(.sm)
                        .foregroundStyle(Palette.inkMuted)
                        .listRowBackground(Color.clear)
                }
                ForEach(session.commandReference.sections, id: \.heading) { section in
                    Section {
                        ForEach(section.entries, id: \.command.usage) { entry in row(entry).listRowBackground(Palette.raised) }
                    } header: {
                        Text(section.heading).formHeader()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.chrome)
            .task { await session.loadCommands(in: roomID) }
            .navigationTitle("Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ entry: CommandReference.Entry) -> some View {
        let command = entry.command
        Button { onUse(command) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.usage)
                    .apText(.ui, .semibold, mono: true)
                    .foregroundStyle(entry.replaced ? Palette.inkMuted : Palette.ink)
                    .strikethrough(entry.replaced)
                if entry.replaced {
                    Text("Replaced by the server's /\(command.name)").apText(.sm).foregroundStyle(Palette.inkMuted)
                } else {
                    CommandDetails(command: command)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Tokens.Size.touchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entry.replaced)
        .accessibilityLabel(entry.replaced ? "\(command.usage), replaced by the server's /\(command.name)" : "Use \(command.usage)")
        .accessibilityHint(entry.replaced ? "" : CommandDetails.spoken(command))
    }
}
