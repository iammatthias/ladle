import ApronKit
import SwiftUI

/// The web's RoomForm, as a sheet: a title and a Markdown description, to start a room or a
/// thread (empty, or suggested from a message by Start Thread) or to edit one. The server's
/// refusal shows in the form, which stays open to try again; once `submit` returns, it closes.
struct RoomFormSheet: View {
    enum Kind { case room, thread }
    enum Mode { case create, edit }

    let kind: Kind
    let mode: Mode
    /// "In general", under a new thread's heading.
    var subtitle: String?
    /// A thread of a private room is private too.
    var isPrivate = false
    /// New Room's Private (§4.2.4): only members see it, and members add others.
    var privateChoice: Binding<Bool>?
    /// An edit's unsaved draft, kept on this device as it is typed (#299).
    var drafting: RoomEditDrafting?
    @State var title: String
    @State var description: String
    let submit: (String, String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool
    @State private var askingDiscard = false
    @State private var askingReplace = false

    /// The edit as it now reads, on the base it began from.
    private var edit: RoomEditDraft? {
        guard var draft = drafting?.begun else { return nil }
        draft.title = title
        draft.description = description
        return draft
    }

    static let titleLimit = 120

    private var noun: String { kind == .thread ? "thread" : "room" }
    private var heading: String {
        switch (mode, kind) {
        case (.create, .thread): "Start Thread"
        case (.create, .room): "New Room"
        case (.edit, _): "Edit \(noun.capitalized)"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                        .focused($titleFocused)
                        .submitLabel(.next)
                        // The web's field takes 120 characters.
                        .onChange(of: title) { if title.count > Self.titleLimit { title = String(title.prefix(Self.titleLimit)) } }
                } header: {
                    if let subtitle { Text(subtitle).formHeader() } else if drafting?.begun.isChanged == true { Text("Unsaved draft").formHeader() }
                } footer: {
                    if isPrivate { Text("Private, like its room: only the room’s members see it.").formFooter() }
                }
                Section {
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(4 ... 12)
                } header: {
                    Text("Description").formHeader()
                } footer: {
                    Text(mode == .edit ? "Markdown" : "Markdown, optional").formFooter()
                }
                if let privateChoice {
                    Section {
                        Toggle(isOn: privateChoice) {
                            Label { Text("Private") } icon: { Lock(tint: Palette.private) }
                        }
                        .tint(Palette.private)
                        .disabled(saving)
                    } footer: {
                        Text("Only members see it, and members add others.").formFooter()
                    }
                }
                if let error {
                    Section { Text(error).apText(.ui).foregroundStyle(Palette.danger) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.chrome)
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if edit?.isChanged == true { askingDiscard = true } else { dismiss() } }
                        .disabled(saving)
                        .confirmationDialog("Discard your changes?", isPresented: $askingDiscard, titleVisibility: .visible) {
                            Button("Discard Changes", role: .destructive) { drafting?.discard(); dismiss() }
                            Button("Keep Draft") { dismiss() }
                        } message: {
                            Text("A kept draft comes back when you edit this \(noun) again.")
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? (mode == .edit ? "Saving…" : "Starting…") : (mode == .edit ? "Save" : kind == .thread ? "Start" : "Create")) {
                        if let edit, drafting?.replacesOthers(edit) == true { askingReplace = true } else { save() }
                    }
                    .disabled(saving)
                }
            }
            .alert("Replace someone else’s changes?", isPresented: $askingReplace) {
                Button("Replace", role: .destructive) { save() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The \(noun) was edited after you began. Saving puts your title and description in place of theirs.")
            }
            .onAppear { titleFocused = true }
            .onChange(of: edit) { if let edit { drafting?.keep(edit) } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, mode == .create, kind == .thread {
            error = "Enter a thread title."
            return
        }
        saving = true
        error = nil
        Task {
            do {
                try await submit(name, description.trimmingCharacters(in: .whitespacesAndNewlines))
                drafting?.discard()
                dismiss()
            } catch {
                saving = false
                self.error = errorText(error)
            }
        }
    }
}

/// How an edit sheet keeps its draft: the edit as it began (a kept one, or the room as it reads),
/// and what keeping, discarding and the check before replacing another's change do with it.
struct RoomEditDrafting {
    let begun: RoomEditDraft
    let keep: (RoomEditDraft) -> Void
    let discard: () -> Void
    let replacesOthers: (RoomEditDraft) -> Bool
}
