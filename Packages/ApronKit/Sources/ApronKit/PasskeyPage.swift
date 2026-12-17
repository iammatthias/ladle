import Foundation

/// A passkey ceremony that goes on at the server's passkey page (§4.10.1), as apron-web's
/// `PasskeyPageNeeded` and `PasskeyPageOffered`: the app opens `authorization` like any sign-in
/// page and finishes with the code that comes back (`ServerSession.finish`).
public enum PasskeyPageRoute: Error, Hashable, Sendable {
    /// Ladle can't run this ceremony here (the RP ID isn't one of this build's associated
    /// domains, the origin doesn't match, the begin sent no options for it), or the page is where
    /// a sign-in last worked: the page opens.
    case needed(Authorization)
    /// The ceremony here ended without a passkey the server took (the sheet was dismissed or
    /// found none, the platform failed, or the server refused the passkey, in `refusal`): the
    /// page may find one, such as one saved for the server's earlier RP ID, so it is offered,
    /// never opened, since the user may only have said no.
    case offered(Authorization, refusal: String?)

    public var authorization: Authorization {
        switch self {
        case .needed(let authorization), .offered(let authorization, _): authorization
        }
    }

    /// The page's host, which the offer names.
    public var host: String { authorization.request.url.host() ?? "" }

    /// The offer's line, as apron-web's `tryPasskeyOn` and `refusedTryOn` less their "Try on
    /// host", which the offer's button says.
    public var offerWords: String {
        if case .offered(_, let refusal?) = self, !refusal.isEmpty {
            let said = refusal.trimmingCharacters(in: .whitespacesAndNewlines)
            return said.last.map { ".!?".contains($0) } == true ? said : said + "."
        }
        if case .passkey(.register, _, _) = authorization.purpose { return "Couldn’t save a passkey here?" }
        return "Didn’t find your passkey?"
    }
}

extension ServerSession {
    /// How long a passkey page that worked is gone to first, as apron-web's `KEPT_MS`: kept from
    /// the first time, not renewed, so a device whose passkey has since moved tries here again.
    public static let passkeyPageKept: TimeInterval = 30 * 24 * 60 * 60

    /// Since when a passkey sign-in has worked on the server's page here, within 30 days of it.
    public var passkeyPageRemembered: Date? {
        guard let since = record.passkeyPageSince, environment.now().timeIntervalSince(since) < Self.passkeyPageKept else { return nil }
        return since
    }
}
