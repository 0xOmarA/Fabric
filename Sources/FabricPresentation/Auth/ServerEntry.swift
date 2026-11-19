package import FabricAPI
internal import FabricCore
internal import Foundation

/// What the user typed in the sign-in sheet's one server field, turned into a discovery input (ES 1.4.3 step 1):
/// a user ID, a bare server name, or a homeserver URL, which skips `.well-known`.
///
/// ```swift
/// let input = try ServerEntry.discoveryInput(from: "@ada:example.org")
/// ```
nonisolated package enum ServerEntry {
    /// The discovery input for `text`; surrounding spaces are ignored.
    package static func discoveryInput(from text: String) throws(ServerEntryError) -> DiscoveryInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .empty
        }
        if trimmed.contains("://") {
            do throws(HomeserverURLError) {
                return .url(try HomeserverURL(validating: trimmed))
            } catch {
                throw .invalidURL(error)
            }
        }
        if trimmed.hasPrefix("@") {
            do throws(IdentifierError) {
                return .userId(try UserId(trimmed))
            } catch {
                throw .invalidUserId
            }
        }
        do throws(IdentifierError) {
            return .serverName(try ServerName(trimmed))
        } catch {
            throw .invalidServerName
        }
    }
}

/// Why the server field cannot be used.
nonisolated package enum ServerEntryError: Error, Sendable, Equatable {
    /// Nothing was typed.
    case empty
    /// A URL that is not a usable homeserver address.
    case invalidURL(HomeserverURLError)
    /// Text starting with `@` that is not a user ID.
    case invalidUserId
    /// Text that is not a server name.
    case invalidServerName
}
