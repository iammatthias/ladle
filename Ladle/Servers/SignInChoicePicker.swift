import ApronKit
import SwiftUI

/// The Connect sheet's "Sign in with", as apron-web's sign-in choices: a segmented control
/// while the choices are few and short, else a stacked list (apron-web #346), where a server's
/// external way reads "External Bluesky" and each row has room for a long label.
struct SignInChoicePicker: View {
    let choices: [SignInChoice]
    @Binding var selection: String

    var body: some View {
        if Self.fitsSegments(choices) {
            Picker("Sign in with", selection: $selection) {
                ForEach(choices) { Text($0.label).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: Tokens.Size.touchTarget)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, Tokens.Space.s2) }
                    row(choice)
                }
            }
            .background(Palette.timeline, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.lineStrong))
        }
    }

    private func row(_ choice: SignInChoice) -> some View {
        let chosen = choice.id == selection
        return Button { selection = choice.id } label: {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s2) {
                if choice.markedExternal {
                    Text("External").apText(.ui).foregroundStyle(Palette.inkMuted).accessibilityHidden(true)
                }
                Text(choice.label).apText(.ui, chosen ? .semibold : .regular).foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Tokens.Space.s2)
                if chosen { Image(systemName: "checkmark").foregroundStyle(Palette.accent).accessibilityHidden(true) }
            }
            .padding(.horizontal, Tokens.Space.s3)
            .padding(.vertical, Tokens.Space.s2)
            .frame(maxWidth: .infinity, minHeight: Tokens.Size.touchTarget, alignment: .leading)
            .background(chosen ? Palette.selected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// Up to five short words fit one row on an iPhone, as Ladle's own names do, but not five
    /// that long: the demo's Passkey, Token, Ethereum, Bluesky and Guest (32 letters) cut
    /// Ethereum short on an iPhone 17, so the row also has a budget for all its labels.
    static func fitsSegments(_ choices: [SignInChoice]) -> Bool {
        choices.count <= 5 && choices.allSatisfy { $0.label.count <= 8 } && choices.reduce(0) { $0 + $1.label.count } <= 28
    }
}
