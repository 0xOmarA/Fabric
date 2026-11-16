import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import Testing

/// The derivation of `SessionPresentation` (ES 1.4.2): definitive states come from the registry stage only, and no
/// transient condition reaches a state that offers sign-in (C56).
@Suite
struct SessionPresentationTests {
    /// Each registry stage and credential read renders as ES 1.4.2 says: an unreadable token waits, a read that races a
    /// stage change waits too, and only soft logout, revocation and retirement ask the user to act.
    @Test func eachStageAndCredentialReadRendersItsState() {
        // Arrange
        let cases: [(SessionFacts, SessionPresentation)] = [
            (SessionFacts(stage: .active, credentials: .readable, restriction: .unrestricted), .active),
            (SessionFacts(stage: .active, credentials: .readable, restriction: .restricted(.suspended, reason: nil)), .restricted(.suspended)),
            (SessionFacts(stage: .active, credentials: .unavailable(.locked), restriction: .unrestricted), .credentialsUnavailable(.locked)),
            (
                SessionFacts(stage: .active, credentials: .notSignedIn(.softLoggedOut), restriction: .unrestricted),
                .credentialsUnavailable(.interactionRequired)
            ),
            (SessionFacts(stage: .softLoggedOut(.serverRequested), credentials: .readable, restriction: .unrestricted), .softLoggedOut(.serverRequested)),
            (SessionFacts(stage: .retired(.deviceRevoked(.invalidGrant)), credentials: .readable, restriction: .unrestricted), .deviceRevoked),
            (SessionFacts(stage: .retired(.copiedFromAnotherMac), credentials: .readable, restriction: .unrestricted), .retired(.copiedFromAnotherMac)),
            (
                SessionFacts(stage: .loggingOut(.serverLogout), credentials: .notSignedIn(.loggingOut), restriction: .unrestricted),
                .signingOut(LogoutProgress(step: .serverLogout))
            ),
            (SessionFacts(stage: .creating(.creatingStore), credentials: .notSignedIn(.creating), restriction: .unrestricted), .signingIn(.creatingStore)),
            (
                SessionFacts(stage: .unknown(UnrecognizedStage(code: 9, detail: nil)), credentials: .readable, restriction: .unrestricted),
                .unsupportedStage
            ),
        ]

        // Act
        let rendered = cases.map { SessionPresentation($0.0) }

        // Assert
        #expect(rendered == cases.map(\.1))
        #expect(LogoutProgress(step: .serverLogout).local == .complete)
        #expect(LogoutProgress(step: .wipingLocal).local == .inProgress)
    }
}
