import FabricAccount
import FabricPresentation
import FabricUI
import Testing

/// Each way a session ends gets a banner sentence of its own (EI 1.10, 1.11; ES 1.8.11), so the person reads why they
/// are asked to sign in: the server signed the session out, the server stopped renewing it (its refresh token was
/// refused), a guest's upgrade was interrupted, or the device was removed. Before 2026-11-15 the first three shared
/// "Your session ended."
struct SessionEndSentenceTests {
    /// The sentence of every session end, and the exact wording of the refused renewal.
    @Test func everyEndOfSessionCauseHasItsOwnSentence() {
        // Arrange
        let ends: [SessionPresentation] = [
            .softLoggedOut(.serverRequested), .softLoggedOut(.refreshTokenExpired), .softLoggedOut(.upgradeInterrupted), .deviceRevoked,
        ]

        // Act
        let sentences = ends.map { BannerCopy.text(of: .session($0)) }

        // Assert
        #expect(Set(sentences).count == ends.count, "\(sentences)")
        #expect(sentences.allSatisfy { !$0.isEmpty })
        #expect(
            BannerCopy.text(of: .session(.softLoggedOut(.refreshTokenExpired)))
                == "The server stopped renewing this session. Sign in again; your messages and keys stay on this Mac.")
    }
}
