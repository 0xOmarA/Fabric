import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricStrings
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
            .network(.connectivity(.noPath)), .network(.rateLimited(retryAfter: .seconds(4))), .finishUncertain,
        ]

        // Act
        let notices = failures.map { SignInNotice($0) }

        // Assert
        #expect(
            notices == [
                .wrongCredentials, .accountDeactivated, .accountRestricted(.locked), .accountRestricted(.suspended), .methodNotOffered,
                nil, .browserUnavailable, .browserUnavailable, .browserFailed(code: 3),
                nil, .callbackInvalid, nil, .registrationAbandoned(.unsupported([])),
                .connection(.offline), .connection(.rateLimited(retryAfter: .seconds(4))), .signInMayHaveFinished,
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
            .deviceAuthorization(.outcomeUnknown(.timedOutAfterSend)), .deviceGrantExpired, .finishUncertain,
        ]

        // Act
        let notices = failures.map { SignInNotice($0) }

        // Assert
        #expect(
            notices == [
                .methodNotOffered, .connection(.offline), .accountCreationNotOffered, .internalFault,
                .browserFailed(code: 9), nil, .callbackInvalid, .connection(.serverUnavailable),
                .connection(.cancelled), .deviceMismatch, .methodNotOffered,
                .connection(.noAnswer), .codeExpired, .signInMayHaveFinished,
            ])
    }

    /// A sign-in whose single-use request left without a readable answer says that Fabric cannot tell whether it
    /// finished, from the strings file, with Try Again; never that it took too long, never that the server did not answer,
    /// and never the token refused.
    @Test func anUncertainEndSaysFabricCannotTellWhetherTheSignInFinished() {
        // Arrange
        var context = SetupContext(serverName: "example.org", values: [:])
        context.retry = .continueWithOAuth

        // Act
        let legacy = SignInNotice(SignInFailure.finishUncertain)
        let oauth = SignInNotice(OAuthFailure.finishUncertain)
        let sentence = legacy.map(AuthCopy.notice)
        let page = legacy.map { SetupPages.weather($0, context: context) }

        // Assert
        #expect(legacy == .signInMayHaveFinished)
        #expect(oauth == .signInMayHaveFinished)
        #expect(sentence == "Fabric couldn't tell whether the sign-in finished. Sign in again.")
        #expect(sentence == L10n.signInMayHaveFinished())
        #expect(sentence != AuthCopy.notice(.browserSignInExpired))
        #expect(sentence != AuthCopy.connection(.noAnswer))
        #expect(sentence != AuthCopy.notice(.wrongCredentials))
        guard case .weather(_, let links)? = page else {
            Issue.record("the uncertain end is no weather line")
            return
        }
        #expect(links.map(\.action) == [.tryAgain])
    }

    /// Each kind of OAuth refusal says what it is (audit test-strength-3, B19): declined by the person (`access_denied`),
    /// refused by the server for a reason of its own (with its code), the server having trouble (`server_error`,
    /// `temporarily_unavailable`), and only answers meant for another sign-in (another `state`); no two read the same,
    /// none reads "not allowed", and only the ones trying again can fix offer Try Again.
    @Test func eachOAuthRefusalSaysWhatItIs() {
        // Arrange
        let failures: [OAuthFailure] = [
            .denied(.accessDenied), .denied(.serverError), .denied(.temporarilyUnavailable), .denied(.invalidScope), .denied(.unauthorizedClient),
            .denied(.unknown("consent_required")), .callbackOfAnotherAttempt,
        ]
        let context = SetupContext(serverName: "example.org", values: [:])
        var retrying = context
        retrying.retry = .continueWithOAuth

        // Act
        let notices = failures.map { SignInNotice($0) }
        let sentences = notices.compactMap { $0.map(AuthCopy.notice) }
        let offersTryAgain = notices.compactMap { $0 }.map { notice in
            if case .weather(_, let links) = SetupPages.weather(notice, context: retrying) { !links.isEmpty } else { false }
        }

        // Assert
        #expect(
            notices == [
                .declined, .authorizationServerTrouble, .authorizationServerTrouble, .refusedByServer(.invalidScope), .refusedByServer(.unauthorizedClient),
                .refusedByServer(.unknown("consent_required")), .answerNotForThisSignIn,
            ])
        #expect(Set([sentences[0], sentences[1], sentences[3], sentences[6]]).count == 4)
        #expect(sentences[3].contains("invalid_scope"))
        #expect(sentences.allSatisfy { !$0.contains("not allowed") })
        #expect(offersTryAgain == [false, true, true, false, false, false, true])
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
