import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricPresentation
import FabricRuntime
import FabricUI
import Testing

/// What the Settings adapters make of an owner run that ended at a challenge no answer could finish
/// (`OperationIntentEnd.authenticationUnavailable`, CR-W12-87): the run cancelled the intent before it ended, so the
/// profile and the administration outcomes name the impasse instead of a cancel, and a photo intent's staged picture
/// is no longer read by anything.
@Suite
struct AuthenticationImpasseOutcomeTests {
    /// A profile edit whose challenge the sheet can never finish reports that impasse, not a cancel by the user.
    @Test func aProfileEditEndedAtAnImpasseReportsTheImpasse() {
        // Arrange
        let end = OwnerOperationEnd.ended(.authenticationUnavailable(.noProgress(.dummy)))

        // Act
        let outcome = ProfileEditOutcome(end)

        // Assert
        #expect(outcome == .failed(.authenticationUnavailable(.noProgress(.dummy))))
    }

    /// A photo change that ended at an impasse had its intent cancelled first, so its staged picture is spent.
    @Test func aPhotoChangeEndedAtAnImpasseSpendsItsStagedPicture() {
        // Arrange
        let end = OwnerOperationEnd.ended(.authenticationUnavailable(.unsupported([])))

        // Act
        let use = StagedPictureUse(after: end)

        // Assert
        #expect(use == .spent)
    }

    /// An administration change whose challenge the sheet can never finish reports that impasse as its connection
    /// failure, not a cancel by the user.
    @Test func anAdministrationChangeEndedAtAnImpasseReportsTheImpasse() {
        // Arrange
        let end = OwnerOperationEnd.ended(.authenticationUnavailable(.noProgress(.terms)))

        // Act
        let outcome = AdminActionOutcome(end)

        // Assert
        #expect(outcome == .failed(.connection(.authenticationUnavailable(.noProgress(.terms)))))
    }
}
