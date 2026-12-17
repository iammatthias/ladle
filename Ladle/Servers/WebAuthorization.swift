import ApronKit
import AuthenticationServices
import SwiftUI

/// A server's sign-in page (§4.12.2) or passkey page (§4.10.1) in `ASWebAuthenticationSession`,
/// through SwiftUI's `WebAuthenticationSession`, never an embedded web view. The page sends the
/// user back to Ladle's own scheme (`app.ladle.ios:/signed-in`), which the session catches.
@MainActor
enum WebAuthorization {
    /// Where the page came back to, or nil when the user closed it.
    static func open(_ request: AuthorizationRequest, session: WebAuthenticationSession) async throws -> URL? {
        do {
            return try await session.authenticate(using: request.url, callback: .customScheme(request.client.callbackScheme), additionalHeaderFields: [:])
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return nil
        }
    }
}
