import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// AA-T9's engine legs (agent access 10.3): every case of every mapped engine failure type maps to its row, and every
/// registered `KindFailureReason` of the production kinds renders into a failed report with its code and sentence.
@Suite(.scratchDirectory)
struct EngineMappingTests {
    /// The account's server.
    private static let server = try! ServerName("example.org")

    /// Every inbox submission failure and store failure maps to the row of 10.3: a full disk and a locked key are
    /// their own `account_unavailable` reasons, a lost lease waits for the owner, and everything else is storage,
    /// never "not found".
    @Test func everySubmitAndStoreFailureMaps() throws {
        // Arrange
        let stores: [StoreFailure] = [
            .fenced(expected: try OwnershipGeneration(1), found: try OwnershipGeneration(2)), .positionMoved, .diskFull, .io(code: 5), .busy, .corrupt,
            .corruptRow(RowLocation(module: SchemaModuleID("agent"), column: "x", defect: .undecodableJSON)), .corruptProjection(ProjectionName("p")),
            .schemaTooNew(.second), .sealingKeyUnavailable(.locked), .constraint(ConstraintName(kind: .storeInvariant, detail: "x")),
            .projectionOrder(ProjectionName("p")),
        ]
        let submits: [CommandSubmitFailure] = [.diskFull, .sealingKeyUnavailable(.denied), .storage(.busy)]

        // Act
        let storeCodes = stores.map { ToolError(store: $0) }
        let submitCodes = submits.map { ToolError(submitting: $0) }

        // Assert
        #expect(
            storeCodes == [
                .waitingForOwner, .waitingForOwner, .accountUnavailable(.storageFull), .accountUnavailable(.storage), .accountUnavailable(.storage),
                .accountUnavailable(.storage), .accountUnavailable(.storage), .accountUnavailable(.storage), .accountUnavailable(.storage),
                .accountUnavailable(.locked), .accountUnavailable(.storage), .accountUnavailable(.storage),
            ])
        #expect(submitCodes == [.accountUnavailable(.storageFull), .accountUnavailable(.locked), .accountUnavailable(.storage)])
    }

    /// Every failure class maps: the network ones to the account's own server unreachable, a rate limit with the
    /// server's delay (one second without one), storage to its reasons, a rejected token and a lost lease to the
    /// owner, an ended session to signed out, a permanent refusal to `server_refused`.
    @Test func everyFailureClassMaps() {
        // Arrange
        let classes: [FailureClass] = [
            .connectivity, .outcomeUnknown, .rateLimited(retryAfter: .milliseconds(2_500)), .rateLimited(retryAfter: nil), .serverTransient,
            .protocolViolation, .storageTransient, .storageFull, .credentialsRejected, .sessionEnded, .needsUser, .permanent, .ownershipLost,
            .storageFatal,
        ]

        // Act
        let errors = classes.map { ToolError(failureClass: $0, server: Self.server) }

        // Assert
        #expect(
            errors == [
                .serverUnreachable(Self.server), .serverUnreachable(Self.server), .rateLimited(retryAfter: .milliseconds(2_500)),
                .rateLimited(retryAfter: .seconds(1)), .serverUnreachable(Self.server), .serverUnreachable(Self.server), .accountUnavailable(.storage),
                .accountUnavailable(.storageFull), .waitingForOwner, .accountUnavailable(.signedOut), .accountUnavailable(.locked),
                .serverRefused(.unknown), .waitingForOwner, .accountUnavailable(.storage),
            ])
        #expect(ToolError(failureClass: .localFault, server: Self.server).code == "internal_fault")
    }

    /// Every network failure of a directory read maps: unreachable by its class, the server's delay for a rate limit,
    /// the read's own not-found for `M_NOT_FOUND`, the typed error code for any other refusal, the owner's turn for
    /// a rejected token; the server's text never reaches the client.
    @Test func everyDirectoryFailureMaps() {
        // Arrange
        let failures: [NetworkFailure] = [
            .connectivity(.dns), .outcomeUnknown(.timedOutAfterSend), .rateLimited(retryAfter: .seconds(3)), .serverUnavailable(status: 502),
            .authentication(.refreshRejected), .authentication(.notSignedIn), .rejected(.notFound, status: 404), .rejected(.forbidden, status: 403),
            .rejected(.limitExceeded(retryAfter: .body(.milliseconds(1_200))), status: 429), .cancelled,
        ]

        // Act
        let errors = failures.map { ToolError(directory: $0, server: Self.server, notFound: .personNotFound) }

        // Assert
        #expect(
            errors == [
                .serverUnreachable(Self.server), .serverUnreachable(Self.server), .rateLimited(retryAfter: .seconds(3)), .serverUnreachable(Self.server),
                .waitingForOwner, .accountUnavailable(.signedOut), .personNotFound, .serverRefused(.forbidden), .rateLimited(retryAfter: .milliseconds(1_200)),
                .serverUnreachable(Self.server),
            ])
    }

    /// Every shared terminal reason becomes a failure with its own code (a cancelled one never reaches a failure: its
    /// report is `cancelled`), and the server's refusal names its error code as a public value.
    @Test func everyTerminalReasonMapsToAFailure() throws {
        // Arrange
        let reasons: [TerminalReason] = [
            .rejected(try ErrorCode("M_FORBIDDEN")), .gaveUp, .cancelled, .localFault, .concurrentEditing, .preconditionFailed, .notPermittedByServer,
        ]

        // Act
        let failures = reasons.map { OperationFailure(.terminal($0)) }

        // Assert
        #expect(
            failures.map(\.code.rawValue) == [
                "server_refused", "gave_up", "cancelled", "internal_fault", "concurrent_editing", "precondition_failed", "not_supported",
            ])
        #expect(failures.map(\.retryable) == [false, true, false, false, true, false, false])
        #expect(failures.first?.errcode == ServerErrorCode("M_FORBIDDEN"))
        #expect(failures.allSatisfy { !$0.message.text.isEmpty })
    }

    /// Every registered failure reason of every production kind renders into a failed report: its code first, its
    /// retry advice and its sentence, with no errcode.
    @Test func everyRegisteredKindFailureReasonRenders() async throws {
        // Arrange
        let reasons = SendRoomEventCommand.failureReasons + MembershipCommand.failureReasons + SetStateCommand.failureReasons
            + OpenDMCommand.failureReasons + MarkReadCommand.failureReasons + FillHistoryCommand.failureReasons + CancelOutgoingCommand.failureReasons
            + WithdrawCommand.failureReasons + ProbeCommand.failureReasons
        let handle = OperationHandle(CommandID.random())

        // Act
        var reports: [OperationReport<ProbeOutcome>] = []
        for reason in reasons {
            reports.append(
                try await OperationReports.report(handle, tool: "probe_converse", status: .failed(.registered(reason))) {
                    _ async throws(ToolError) -> ProbeOutcome in ProbeOutcome(kind: OperationCode("none"), label: nil)
                })
        }

        // Assert
        #expect(!reasons.isEmpty)
        #expect(reports.map(\.state) == Array(repeating: .failed, count: reasons.count))
        #expect(reports.map { $0.failure?.code.rawValue } == reasons.map(\.code))
        #expect(reports.map { $0.failure?.message.text } == reasons.map(\.sentence))
        #expect(reports.map { $0.failure?.retryable } == reasons.map { $0.retry == .mayRetry })
    }
}
