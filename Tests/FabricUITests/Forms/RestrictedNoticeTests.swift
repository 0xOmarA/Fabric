import FabricAPI
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// What a form says when the server refused its request because it locked or suspended the account (ES 1.4.5; DESIGN
/// 3.24.8; CR-W12-72): the refusal is its own notice, never "your session needs attention", and the sentence names the
/// restriction when it is known.
struct RestrictedNoticeTests {
    /// A refusal with a restriction is the restriction's notice, whatever reason the server gave; a rejected token stays
    /// a session that needs attention.
    @Test func restrictionRefusalIsItsOwnNotice() {
        // Arrange
        let failures: [NetworkFailure] = [
            .authentication(.accountRestricted(.locked, reason: UserText("Locked"))), .authentication(.accountRestricted(.suspended, reason: nil)),
            .authentication(.tokenRejected(generation: .initial, softLogout: .soft)),
        ]

        // Act
        let notices = failures.map(ConnectionNotice.init)

        // Assert
        #expect(notices == [.accountRestricted(.locked), .accountRestricted(.suspended), .sessionNeedsAttention])
    }

    /// The forms' sentence and the security pane's say which restriction refused the request, one sentence each, none
    /// of them the session sentence.
    @Test func restrictionSentencesNameTheRestriction() {
        // Arrange
        let restrictions: [AccountRestriction?] = [.locked, .suspended, nil]

        // Act
        let forms = restrictions.map { AuthCopy.connection(.accountRestricted($0)) }
        let security = restrictions.map { SecurityCopy.result(.failed(.accountRestricted($0))) }

        // Assert
        #expect(forms[0].contains("locked"))
        #expect(forms[1].contains("suspended"))
        #expect(Set(forms).count == 3)
        #expect(security == forms)
        #expect(!forms.contains(AuthCopy.connection(.sessionNeedsAttention)))
    }
}
