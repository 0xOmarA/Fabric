package import FabricCore

/// The one place FabricSearch reads user text out of its wrapper (BB 7.3, lint L5; this file is on
/// `scripts/reveal-allowlist.txt`).
///
/// Message text is tokenised, sealed and post-filtered here in Swift, so the search index needs the characters;
/// every other file passes `UserText` along unopened, and nothing here logs it.
package enum SearchTextAccess {
    /// The characters of `text`, for normalisation, sealing and the post-filter.
    package static func characters(of text: UserText) -> String {
        text.revealForDisplay()
    }
}
