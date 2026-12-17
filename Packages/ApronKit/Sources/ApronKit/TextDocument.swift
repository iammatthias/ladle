import Foundation

/// An uploaded text file the document viewer shows, as apron-web's (#251, #302, #303): Markdown
/// rendered as a message body is, plain text as written. An upload embed carries no type
/// (§4.8.4), so its name says which.
public enum TextDocument {
    public enum Kind: Hashable, Sendable {
        case markdown
        case text
    }

    /// Larger than this isn't rendered, as the web's `MAX_DOC_BYTES`: a long README is tens of KB.
    public static let maxBytes = 1024 * 1024

    /// The `UserDefaults` key for Wrap Lines on a plain text file, kept on this device as the
    /// web's `apron.docWrap`; unset, long lines don't wrap.
    public static let wrapKey = "docWrap"

    /// How the viewer shows a file named `name`; nil for a file it doesn't show.
    public static func kind(of name: String) -> Kind? {
        let lower = name.trimmingCharacters(in: .whitespaces).lowercased()
        if [".md", ".markdown", ".mdown", ".mkd"].contains(where: lower.hasSuffix) { return .markdown }
        if lower.hasSuffix(".txt") { return .text }
        return nil
    }

    /// The file's text as UTF-8, a byte it can't read as the replacement character and a byte
    /// order mark dropped, as the web's `TextDecoder`; nil past `maxBytes`.
    public static func text(of data: Data) -> String? {
        guard data.count <= maxBytes else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }
}
