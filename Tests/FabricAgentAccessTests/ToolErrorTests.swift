import FabricAPI
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// `ToolError`'s wire forms (agent access 10.1, 10.2): the code first in the text, the error object, and the fixed
/// JSON-RPC code of a read per era.
@Suite(.scratchDirectory)
struct ToolErrorTests {
    @Test func confirmationRequiredCarriesThePromptAndTheToken() {
        let required = ToolError.confirmationRequired(.issued(ConfirmationPrompt(key: "go", text: "Send it?"), token: SealedToken(text: "s1.abc")))
        let declined = ToolError.confirmationDeclined

        let objects = [required.errorObject, declined.errorObject]

        #expect(
            objects == [
                ["code": "confirmation_required", "retryable": true, "prompt": "Send it?", "confirmation": "s1.abc"],
                ["code": "confirmation_declined", "retryable": false],
            ])
        #expect(required.message.hasPrefix("confirmation_required: "))
        #expect(declined.message == "confirmation_declined: The confirmation was declined, so nothing was done.")
    }

    /// One value of every case.
    private static let samples: [ToolError] = [
        .invalidArgument(.missing(JSONPointer.root)), .accountRequired([]), .accountNotFound, .accountUnavailable(.locked),
        .conversationNotFound, .notInConversation(.joined), .eventNotFound, .personNotFound, .personBlocked, .encryptedConversationsExcluded, .operationNotFound,
        .notSupported(GateFact(text: "spec:v1.16")), .needsFullAccount(.guestAccount), .factsUnknown(GateFact(text: "power:unknown")),
        .notPermittedInConversation(GateFact(text: "power:kick:50/0")), .scopeInsufficient(.readAndSend), .clientNotApproved(RequestCode("K7Q-42F")!),
        .clientDenied, .clientUnidentifiable, .rateLimited(retryAfter: .seconds(2)), .busy(retryAfter: .milliseconds(1)), .tooManyWaits,
        .cursorInvalid, .cursorExpired, .waitingForOwner, .serverUnreachable(try! ServerName("example.org")), .resultTooLarge,
        .fabricRestarted, .internalFault(FaultReference(random: 0xDEAD_BEEF)), .noPendingInvite, .serverRefused(.forbidden),
        .requestIdConflict, .notCancellable, .confirmationRequired(.issued(Self.prompt, token: SealedToken(text: "s1.token"))),
        .confirmationDeclined, .attachmentTooLarge(bytes: 4_194_305),
        .otherServerNotAllowed,
    ]

    private static let prompt = ConfirmationPrompt(key: "go", text: "Send it?")

    /// Every message starts with its code and a colon, every common code is in `commonCodes` (so no domain failure can
    /// take one), and no two cases share a code.
    @Test func everyMessageStartsWithItsOwnCode() {
        let errors = Self.samples

        let codes = errors.map(\.code)

        #expect(errors.allSatisfy { $0.message.hasPrefix($0.code + ": ") })
        #expect(Set(codes) == ToolError.commonCodes)
        #expect(Set(codes).count == codes.count)
    }

    /// `retry_after_seconds` is the delay rounded up to whole seconds, at least one, and the fact travels in the
    /// error object.
    @Test func errorObjectCarriesTheDelayAndTheFact() {
        let limited = ToolError.rateLimited(retryAfter: .milliseconds(1_500))
        let busy = ToolError.busy(retryAfter: .milliseconds(1))
        let refused = ToolError.notPermittedInConversation(GateFact(text: "power:kick:50/0"))

        let objects = [limited.errorObject, busy.errorObject, refused.errorObject]

        #expect(
            objects == [
                ["code": "rate_limited", "retryable": true, "retry_after_seconds": 2],
                ["code": "busy", "retryable": true, "retry_after_seconds": 1],
                ["code": "not_permitted_in_conversation", "retryable": false, "fact": "power:kick:50/0"],
            ])
    }

    /// A read that hits a not-found case answers `-32602` in the modern era and `-32002` in the legacy ones; the
    /// other rows of 10.1's table hold in both.
    @Test func readFaultsFollowTheResourceTablePerEra() {
        let eras: [MCPEra] = [.modern, .legacy(.legacy), .legacy(.legacyJune)]

        let notFound = eras.map { ToolError.conversationNotFound.readCode(era: $0) }
        let others = [
            ToolError.clientDenied, .busy(retryAfter: .seconds(1)), .factsUnknown(GateFact(text: "x")), .scopeInsufficient(.read),
            .resultTooLarge, .cursorExpired, .accountRequired([]), .internalFault(FaultReference(random: 1)), .fabricRestarted,
        ].map { $0.readCode(era: .modern) }

        #expect(notFound == [.invalidParams, .resourceNotFound, .resourceNotFound])
        #expect(
            others == [.notApproved, .busy, .unavailable, .refused, .tooLarge, .cursorExpired, .invalidParams, .internalError, .restarted])
    }

    /// A server's refusal names its error code as a public value in the sentence and the error object, and a refusal
    /// that carried no code says so; `server_unreachable` names the server only in the error object's `ids`, since it
    /// may be one a stranger chose (agent access 4.9).
    @Test func serverRefusalNamesItsErrcodeAndUnreachableNamesTheServer() throws {
        let refused = ToolError.serverRefused(.forbidden)
        let bare = ToolError.serverRefused(.noMatrixBody)
        let unreachable = ToolError.serverUnreachable(try ServerName("example.org"))

        let texts = [refused.message, bare.message, unreachable.message]

        #expect(
            texts == [
                "server_refused: The server refused this (M_FORBIDDEN).", "server_refused: The server refused this (no errcode).",
                "server_unreachable: The server could not be reached. Try again later.",
            ])
        #expect(refused.errorObject == ["code": "server_refused", "retryable": false, "errcode": "M_FORBIDDEN"])
        #expect(unreachable.errorObject == ["code": "server_unreachable", "retryable": true, "ids": ["server": "example.org"]])
        #expect(unreachable.retryable)
    }

    @Test func faultReferenceIsEightHexDigits() {
        let random: UInt32 = 0x0012_ABCD

        let reference = FaultReference(random: random)

        #expect(reference.text == "0012abcd")
    }

    /// A domain failure's sentence fills its slots with the thrown values only: the message starts with its code, the
    /// account, number and fact appear where the template put them, and the retryable flag reaches the error object.
    /// A throw that leaves a slot unfilled answers `internal_fault`, never a sentence with a hole.
    @Test func domainFailureFillsEverySlotOrIsAnInternalFault() throws {
        let checked = try #require(CheckedIdentifier("@alice:example.org"))
        let alice = try #require(OwnIdentifier(checked, among: OwnAccounts([try UserId("@alice:example.org")])))
        let values = FailureValues(account: alice, number: 3, fact: GateFact(text: "spec:v1.16"))
        let partial = FailureValues(account: alice)

        let filled = ToolError.domain(DeviceFailure.tooManyDevices, filling: values)
        let unfilled = ToolError.domain(DeviceFailure.tooManyDevices, filling: partial)

        #expect(filled.message == "too_many_devices: @alice:example.org has 3 devices over the limit (spec:v1.16).")
        #expect(filled.errorObject == ["code": "too_many_devices", "retryable": true])
        #expect(unfilled.code == "internal_fault")
    }
}

/// A domain failure whose sentence uses every slot.
private enum DeviceFailure: ToolDomainFailure {
    case tooManyDevices

    /// A retryable registration with an account, a number and a fact.
    var registration: DomainFailureRegistration {
        DomainFailureRegistration(
            code: "too_many_devices", retryable: true, template: "\(.account) has \(.number) devices over the limit (\(.fact)).")
    }
}
