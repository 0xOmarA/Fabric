package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricWork

/// The total mapping from the engine's failures to what a client sees (agent access 10.3): one exhaustive `switch` per
/// engine failure type, with no `default`, so a new engine case does not compile until it is mapped. A failure the
/// framework learns before or while submitting is a `ToolError`; a failure of a durable command after the inbox
/// accepted it is a `failed` report with the same code (`OperationFailure`), because it has a handle.
extension ToolError {
    /// A command the inbox did not record: the disk is full, the sealing key is not available, or another store
    /// failure. Nothing was written, so the call answers an error rather than a report.
    package init(submitting failure: CommandSubmitFailure) {
        switch failure {
        case .diskFull: self = .accountUnavailable(.storageFull)
        case .sealingKeyUnavailable: self = .accountUnavailable(.locked)
        case .storage(let store): self = ToolError(store: store)
        }
    }

    /// A store read or write that failed: never "not found" for a row that will not open (backbone 5.5); a lost lease
    /// is the owner's to resolve, so it is `waiting_for_owner`; the agent never prompts for the Keychain.
    package init(store failure: StoreFailure) {
        switch failure {
        case .diskFull: self = .accountUnavailable(.storageFull)
        case .sealingKeyUnavailable: self = .accountUnavailable(.locked)
        case .fenced, .positionMoved: self = .waitingForOwner
        case .io, .busy, .corrupt, .corruptRow, .corruptProjection, .schemaTooNew, .constraint, .projectionOrder:
            self = .accountUnavailable(.storage)
        }
    }

    /// A failure class met while serving a call on `server`'s account (10.3's `FailureClass` row).
    package init(failureClass: FailureClass, server: ServerName) {
        switch failureClass {
        case .connectivity, .outcomeUnknown, .serverTransient, .protocolViolation: self = .serverUnreachable(server)
        case .rateLimited(let delay): self = .rateLimited(retryAfter: delay ?? .seconds(1))
        case .storageTransient, .storageFatal: self = .accountUnavailable(.storage)
        case .storageFull: self = .accountUnavailable(.storageFull)
        case .credentialsRejected, .ownershipLost: self = .waitingForOwner
        case .sessionEnded: self = .accountUnavailable(.signedOut)
        case .needsUser: self = .accountUnavailable(.locked)
        case .permanent: self = .serverRefused(.unknown)
        case .localFault: self = .internalFault(FaultReference.logged("a call met a local fault"))
        }
    }

    /// A directory read's failure on `server`'s account (6.2): unreachable or refused by its class, the server's
    /// delay rounded up for a rate limit, and `notFound` for `M_NOT_FOUND`, which the read names (`person_not_found` for
    /// a profile, `conversation_not_found` for an alias). The server's error text never reaches the client.
    package init(directory failure: NetworkFailure, server: ServerName, notFound: ToolError) {
        switch failure {
        case .connectivity, .outcomeUnknown, .serverUnavailable, .protocolViolation, .cancelled:
            self = .serverUnreachable(server)
        case .rateLimited(let delay):
            self = .rateLimited(retryAfter: delay ?? .seconds(1))
        case .authentication(.tokenRejected), .authentication(.refreshRejected), .authentication(.identityTokenRejected):
            self = .waitingForOwner
        case .authentication(.accountRestricted), .authentication(.notSignedIn):
            self = .accountUnavailable(.signedOut)
        case .interactiveAuthRequired:
            self = .serverRefused(.unauthorized)
        case .rejected(.notFound, _):
            self = notFound
        case .rejected(.limitExceeded(let delay), _):
            self = .rateLimited(retryAfter: delay.duration ?? .seconds(1))
        case .rejected(let kind, _):
            self = .serverRefused(kind)
        case .localFault:
            self = .internalFault(FaultReference.logged("a directory read could not be built"))
        }
    }
}

extension OperationFailure {
    /// A failed operation's reason (10.3): a kind's registered reason with its code and sentence, or a shared
    /// terminal reason mapped here. `cancelled` never reaches this: a cancelled intent's report is `cancelled`.
    package init(_ failure: KindFailure) {
        switch failure {
        case .registered(let reason):
            self.init(
                code: OperationCode(reason.code), retryable: reason.retry == .mayRetry, message: FabricSentence(reason.sentence), errcode: nil)
        case .terminal(let reason):
            self.init(terminal: reason)
        }
    }

    /// A shared terminal reason's code and Fabric's sentence.
    private init(terminal reason: TerminalReason) {
        switch reason {
        case .rejected(let code):
            let refusal = RefusalCode(code)
            self.init(code: OperationCode("server_refused"), retryable: false, message: FabricSentence(refusal.sentence), errcode: refusal.labelled)
        case .notPermittedByServer:
            self.init(
                code: OperationCode("not_supported"), retryable: false, message: FabricSentence("The account's server does not allow this."),
                errcode: nil)
        case .gaveUp:
            self.init(
                code: OperationCode("gave_up"), retryable: true,
                message: FabricSentence("Fabric stopped retrying because the server could not be reached. Try again later."), errcode: nil)
        case .cancelled:
            self.init(code: OperationCode("cancelled"), retryable: false, message: FabricSentence("The operation was cancelled."), errcode: nil)
        case .concurrentEditing:
            self.init(
                code: OperationCode("concurrent_editing"), retryable: true,
                message: FabricSentence("Someone changed this at the same time. Call again to apply the change to the new state."), errcode: nil)
        case .preconditionFailed:
            self.init(
                code: OperationCode("precondition_failed"), retryable: false,
                message: FabricSentence("The conversation changed, so this no longer applies."), errcode: nil)
        case .notConfirmed:
            self.init(
                code: OperationCode("not_confirmed"), retryable: false,
                message: FabricSentence("The server accepted this but does not show it yet. Look again later."), errcode: nil)
        case .localFault:
            self.init(
                code: OperationCode("internal_fault"), retryable: false,
                message: FabricSentence("Something went wrong inside Fabric. Try again; if it keeps happening, tell the user."), errcode: nil)
        }
    }
}
