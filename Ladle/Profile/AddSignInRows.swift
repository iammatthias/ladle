import ApronKit
import AuthenticationServices
import SwiftUI

/// Ways back into the signed-in account, as apron-web's Profile sign-in rows: Add Passkey, Add
/// Email (address, then the emailed code) and an Add row for the server's sign-in page, one per
/// `ext:auth_external` way (apron-web #341), each where the server signs in with it and by its
/// label. Each is added on the signed-in connection (§4.11.1, §4.12.4); a link of no addition
/// here never adds, it signs in.
struct AddSignInRows: View {
    let session: ServerSession
    @State private var adding: Adding?

    init(session: ServerSession, adding: Adding? = nil) {
        self.session = session
        _adding = State(initialValue: adding)
    }
    @State private var busy = false
    @State private var notice: String?
    @State private var problem: String?
    /// The server's passkey page, offered after the sheet here saved none (§4.10.1).
    @State private var passkeyOffer: PasskeyPageRoute?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    /// An email being added: its address, then the emailed code.
    struct Adding: Equatable {
        var email = ""
        var code = ""
        var codeSent = false

        init(email: String = "", code: String = "", codeSent: Bool = false) {
            self.email = email
            self.code = code
            self.codeSent = codeSent
        }
    }

    private var offered: [String] { session.server?.auth ?? [] }

    var body: some View {
        if busy, adding == nil {
            Label("Confirm on your device…", systemImage: "person.badge.key").apText(.ui).foregroundStyle(Palette.inkMuted)
        }
        if adding == nil {
            if offered.contains("webauthn") {
                Button("Add \(session.server?.labels["webauthn"] ?? "Passkey")", systemImage: "person.badge.key") { addPasskey() }
                    .disabled(busy || session.status != .signedIn)
                if let passkeyOffer {
                    PasskeyPageOffer(route: passkeyOffer) { addOnPage(passkeyOffer.authorization) }
                } else if !PasskeyDomains.app.covers(server: session.record.url), let host = session.record.url.host() {
                    Text(PasskeyDomains.pageFirstWords(for: host, action: .register)).formFooter()
                }
            }
            if offered.contains("email") {
                Button("Add \(session.server?.labels["email"] ?? "Email")", systemImage: "envelope") { adding = Adding() }
                    .disabled(busy || session.status != .signedIn)
            }
            if offered.contains("external") {
                ForEach(externalWays, id: \.self) { way in
                    Button("Add \(way.label)", systemImage: "arrow.up.forward.app") { addExternal(prefer: way.id) }
                        .disabled(busy || session.status != .signedIn)
                }
            }
        } else if let form = adding {
            addForm(form)
        }
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").apText(.sm).foregroundStyle(Palette.danger)
        } else if let notice {
            Label(notice, systemImage: "checkmark.circle").apText(.sm).foregroundStyle(Palette.ok)
        }
    }

    /// The server's ways (`ext:auth_external`), else its one page by its label.
    private var externalWays: [ExternalOption] {
        session.server?.externalOptions ?? [ExternalOption(id: "", label: session.server?.labels["external"] ?? "External Sign-In")]
    }

    @ViewBuilder
    private func addForm(_ form: Adding) -> some View {
        if !form.codeSent {
            TextField("Email address to add", text: binding(\.email), prompt: Text("you@example.com"))
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(proceed)
            Button("Send Code", action: proceed).disabled(busy || form.email.trimmingCharacters(in: .whitespaces).isEmpty)
        } else {
            TextField("Code from the email", text: binding(\.code), prompt: Text("Code"))
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(proceed)
            Text("If the server can send to \(form.email), a code is on its way.").formFooter()
            Button("Add", action: proceed).disabled(busy || form.code.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Button("Cancel", role: .cancel) { adding = nil }.disabled(busy)
    }

    private func binding(_ key: WritableKeyPath<Adding, String>) -> Binding<String> {
        Binding { adding?[keyPath: key] ?? "" } set: { adding?[keyPath: key] = $0 }
    }

    private func run(_ work: @escaping () async throws -> Void, scheme: String) {
        busy = true
        problem = nil
        notice = nil
        Task {
            defer { busy = false }
            do { try await work() } catch PasskeyError.cancelled {
                problem = "Cancelled."
            } catch AuthorizationError.declined {
            } catch {
                problem = additionErrorText(error, scheme: scheme)
            }
        }
    }

    private func addPasskey() {
        passkeyOffer = nil
        run({
            do {
                try await session.usePasskey(.register, with: PlatformPasskeys())
            } catch PasskeyPageRoute.needed(let authorization) {
                guard try await savedOnPage(authorization) else { return }
            } catch let route as PasskeyPageRoute {
                passkeyOffer = route
                return
            }
            notice = "Passkey saved. This server will ask your device next time."
        }, scheme: "webauthn")
    }

    /// The passkey page an offer named, from the user's tap.
    private func addOnPage(_ authorization: Authorization) {
        run({
            guard try await savedOnPage(authorization) else { return }
            passkeyOffer = nil
            notice = "Passkey saved. This server will ask your device next time."
        }, scheme: "webauthn")
    }

    /// The server's passkey page, then the code it came back with; false when the page was closed.
    private func savedOnPage(_ authorization: Authorization) async throws -> Bool {
        guard let returned = try await WebAuthorization.open(authorization.request, session: webAuthenticationSession) else { return false }
        try await session.finish(authorization, returnedTo: returned)
        return true
    }

    private func proceed() {
        guard let form = adding, !busy else { return }
        run({
            if !form.codeSent {
                try await session.proposeEmailAddition(form.email)
                adding?.codeSent = true
            } else {
                try await session.approveAddition(code: form.code)
                adding = nil
                notice = "Added \(form.email.trimmingCharacters(in: .whitespaces)) · sign in with it anywhere"
            }
        }, scheme: "email")
    }

    /// The server's page for the way picked, whose code adds it to this account (§4.12.4).
    private func addExternal(prefer: String) {
        run({
            let authorization = try await session.beginExternalAddition(prefer: prefer.isEmpty ? nil : prefer)
            guard let returned = try await WebAuthorization.open(authorization.request, session: webAuthenticationSession) else { return }
            try await session.finish(authorization, returnedTo: returned)
            notice = "Added · sign in with it anywhere"
        }, scheme: "external")
    }
}
