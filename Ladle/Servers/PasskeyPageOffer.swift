import ApronKit
import AuthenticationServices
import SwiftUI

/// apron-web's "Didn’t find your passkey? Try on host" (#311, #314): a passkey ceremony that
/// ended here without one the server took offers the server's passkey page, never opens it,
/// since the user may only have said no.
struct PasskeyPageOffer: View {
    let route: PasskeyPageRoute
    let onTry: () -> Void

    var body: some View {
        Callout {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(route.offerWords).apText(.ui)
                Button("Try on \(route.host)", systemImage: "arrow.up.forward.app", action: onTry)
                    .buttonStyle(GhostButtonStyle(tone: Palette.accent))
                    .touchTarget()
            }
        }
    }
}
