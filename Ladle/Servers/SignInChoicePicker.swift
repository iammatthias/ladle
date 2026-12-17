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
            ViewThatFits(in: .horizontal) {
                segments
                stacked
            }
        } else {
            stacked
        }
    }

    /// The segmented control, measured first: it gives every segment the widest label's width,
    /// so the row fits only if that many of the widest do, else UIKit cuts labels short.
    private var segments: some View {
        EqualWidthRow {
            ForEach(choices) { choice in
                Text(choice.label).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                    .padding(.horizontal, Tokens.Space.s3)
            }
        }
        .hidden()
        .frame(maxWidth: .infinity)
        .overlay {
            Picker("Sign in with", selection: $selection) {
                ForEach(choices) { Text($0.label).tag($0.id) }
            }
            .pickerStyle(.segmented)
        }
        .frame(minHeight: Tokens.Size.touchTarget)
    }

    private var stacked: some View {
        VStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, Tokens.Space.s2) }
                row(choice)
            }
        }
        .background(Palette.timeline, in: RoundedRectangle(cornerRadius: Tokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.md).strokeBorder(Palette.lineStrong))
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

    /// More than five choices, or a label past a short word, always stack (apron-web #346); fewer
    /// and shorter ones are measured against the width there is (`segments`).
    static func fitsSegments(_ choices: [SignInChoice]) -> Bool {
        choices.count <= 5 && choices.allSatisfy { $0.label.count <= 12 }
    }

}

/// Lays its subviews out side by side, each as wide as the widest: the width a segmented control
/// needs to show every label whole.
private struct EqualWidthRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: (sizes.map(\.width).max() ?? 0) * CGFloat(sizes.count), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width / CGFloat(max(subviews.count, 1))
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + width * CGFloat(index), y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}
