import Foundation

/// Clients sign in to the tracker on the owner's website with their email address and house number instead of a code
/// (server/lookup.mjs). Email addresses never leave the phone for this: per site the snapshot carries
///   lookup = SHA-256 of "<salt>|<email>|<house number>"   (lowercase hex)
/// and the business's random salt. The server hashes what the visitor types the same way and compares.
/// `normalizeEmail` must stay the same as normalizeEmail in server/lookup.mjs.
public enum PortalLookup {
    /// Trimmed and lowercased. Dots and plus tags are kept: "Pat.Miller+snow@Example.com " -> "pat.miller+snow@example.com".
    /// Empty when it is not email-shaped: no "@" with text on both sides, a space inside, or over 254 characters.
    public static func normalizeEmail(_ text: String) -> String {
        let e = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !e.isEmpty, e.utf16.count <= 254, !e.contains(where: { $0.isWhitespace }),
              let at = e.firstIndex(of: "@"), at != e.startIndex, e.index(after: at) != e.endIndex else { return "" }
        return e
    }

    /// The leading digits of the address: "14B Elm Ave" -> "14". Empty when the address does not start with a number.
    public static func houseNumber(_ address: String) -> String {
        String(address.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isASCII && $0.isNumber }.prefix(10))
    }

    public static func isSalt(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// 16 random bytes as 32 lowercase hex characters.
    public static func newSalt() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }

    /// Nil when there is no usable salt, email or house number: that site simply cannot be found by email.
    public static func lookup(salt: String, email: String, houseNumber: String) -> String? {
        let e = normalizeEmail(email)
        guard isSalt(salt), !e.isEmpty, !houseNumber.isEmpty else { return nil }
        return SHA256.hex("\(salt)|\(e)|\(houseNumber)")
    }

    /// The sign-in hash for one client site: the client's email and the house number of the site address.
    public static func lookup(salt: String, customer: Customer, site: Site) -> String? {
        lookup(salt: salt, email: customer.email, houseNumber: houseNumber(site.address))
    }
}

extension AppData {
    /// Makes the business's sign-in salt once. Changing it later would only mean the server needs a new publish.
    public mutating func ensurePortalLookupSalt() {
        if !PortalLookup.isSalt(portalLookupSalt) { portalLookupSalt = PortalLookup.newSalt() }
    }
}
