import FabricAPI
import FabricAccount
import FabricCore
import FabricWork
import Testing

@testable import FabricUI

/// How every failure the sign-in executors report becomes what the sheet tells the user.
struct SignInNoticeTests {
    /// Every legacy sign-in failure maps to one notice, and the user's own cancellations to none.
    @Test func everyLegacyFailureMapsToItsNoticeAndCancellationsToNone() {
        // Arrange
        let failures: [SignInFailure] = [
            .wrongCredentials, .userDeactivated, .accountRestricted(.locked), .accountRestricted(.suspended), .methodNotOffered,
            .browser(.cancelledByUser), .browser(.alreadyInProgress), .browser(.presentationUnavailable), .browser(.systemFailure(code: 3)),
            .cancelled, .callbackInvalid, .interactiveAuthentication(.cancelledByUser), .interactiveAuthentication(.unsupported([])),
            .network(.connectivity(.noPath)), .network(.rateLimited(retryAfter: .seconds(4))),
        ]

        // Act
        let notices = failures.map { SignInNotice($0) }

        // Assert
        #expect(
            notices == [
                .wrongCredentials, .accountDeactivated, .accountRestricted(.locked), .accountRestricted(.suspended), .methodNotOffered,
                nil, .browserUnavailable, .browserUnavailable, .browserFailed(code: 3),
                nil, .callbackInvalid, nil, .registrationAbandoned(.unsupported([])),
                .connection(.offline), .connection(.rateLimited(retryAfter: .seconds(4))),
            ])
    }

    /// The server's `M_WEAK_PASSWORD` has its own notice, which says what to do, instead of the generic refusal every
    /// other rejected request shows.
    @Test func weakPasswordHasItsOwnNotice() {
        // Arrange
        let failure = SignInFailure.weakPassword
        let refusal = AuthCopy.connection(ConnectionNotice(NetworkFailure.rejected(.weakPassword, status: 400)))

        // Act
        let notice = SignInNotice(failure)

        // Assert
        #expect(notice == .weakPassword)
        #expect(notice.map(AuthCopy.notice) == "The server wants a stronger password. Choose a longer one, or one with more kinds of characters.")
        #expect(notice.map(AuthCopy.notice) != refusal)
    }

    /// Every OAuth failure maps to one notice, and the user's own cancellation to none.
    @Test func everyOAuthFailureMapsToItsNoticeAndCancellationToNone() throws {
        // Arrange
        let device = try DeviceId("ABCDEFGHIJ")
        let failures: [OAuthFailure] = [
            .registrationNotOffered, .registration(.connectivity(.dns)), .attempt(.signUpNotOffered), .attempt(.unbuildableURL),
            .browser(.systemFailure(code: 9)), .cancelled, .malformedCallback, .exchange(.serverUnavailable(status: 503)),
            .identity(.cancelled), .deviceMismatch(requested: device, granted: nil), .deviceGrantNotOffered,
            .deviceAuthorization(.outcomeUnknown(.timedOutAfterSend)), .deviceGrantExpired,
        ]

        // Act
        let notices = failures.map { SignInNotice($0) }

        // Assert
        #expect(
            notices == [
                .methodNotOffered, .connection(.offline), .accountCreationNotOffered, .internalFault,
                .browserFailed(code: 9), nil, .callbackInvalid, .connection(.serverUnavailable),
                .connection(.cancelled), .deviceMismatch, .methodNotOffered,
                .connection(.noAnswer), .codeExpired,
            ])
    }

    /// Connection notices keep the server's definitive answer and tell sessions that need attention apart.
    @Test func connectionNoticesKeepDefinitiveAnswersAndSessionProblems() {
        // Arrange
        let failures: [NetworkFailure] = [
            .rejected(.userInUse, status: 400), .protocolViolation(.unreadable(offset: 0)), .authentication(.notSignedIn), .localFault(.unclassifiedTransportOutcome),
        ]

        // Act
        let notices = failures.map { ConnectionNotice($0) }

        // Assert
        #expect(notices == [.refused(.userInUse), .unreadableAnswer, .sessionNeedsAttention, .internalFault])
    }

    /// An account operation the server's facts withheld before sending reads as the server's `M_FORBIDDEN`, beside a
    /// server refusal that keeps its own code and the ends that are no refusal at all.
    @Test func accountOperationWithheldByServerReadsAsForbiddenRefusal() throws {
        // Arrange
        let unknown = try ErrorCode("ORG_EXAMPLE_UNKNOWN")
        let reasons: [TerminalReason] = [
            .notPermittedByServer, .rejected(try ErrorCode("M_USER_IN_USE")), .rejected(unknown), .gaveUp, .cancelled,
            .localFault, .concurrentEditing, .preconditionFailed,
        ]

        // Act
        let notices = reasons.map { ConnectionNotice($0) }

        // Assert
        #expect(
            notices == [
                .refused(.forbidden), .refused(.userInUse), .refused(.unrecognizedCode(unknown)), .noAnswer, .cancelled,
                .internalFault, .internalFault, .internalFault,
            ])
    }

    /// A room administration request the server's facts withheld before sending reads as the server's `M_FORBIDDEN`
    /// refusal, so the room form shows the not-allowed sentence rather than a Fabric fault.
    @Test func roomAdministrationWithheldByServerReadsAsForbiddenRefusal() throws {
        // Arrange
        let unknown = try ErrorCode("ORG_EXAMPLE_UNKNOWN")
        let reasons: [TerminalReason] = [
            .notPermittedByServer, .rejected(try ErrorCode("M_ROOM_IN_USE")), .rejected(unknown), .gaveUp, .cancelled,
            .localFault, .concurrentEditing, .preconditionFailed,
        ]

        // Act
        let failures = reasons.map { RoomAdminFailure($0) }

        // Assert
        #expect(
            failures == [
                .connection(.refused(.forbidden)), .connection(.refused(.roomInUse)), .connection(.refused(.unrecognizedCode(unknown))),
                .connection(.noAnswer), .connection(.cancelled), .connection(.internalFault), .connection(.internalFault),
                .connection(.internalFault),
            ])
    }
}
