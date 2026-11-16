internal import FabricCore
internal import FabricCrypto
package import FabricProtocol
internal import FabricWork

/// The pure, total transition function of verification flows (EI 1.24; verification report mode 4, spec S9).
///
/// `transition` maps a phase, an input and the context to the next phase and the effects to execute after it
/// commits; it reads nothing else and writes nothing, so every order of events, duplicates included, can be
/// explored by the property test. The rules of the transition table:
///
/// | Situation | Rule |
/// |-----------|------|
/// | Duplicate event | ignored (`VerificationFlowState` filters it before the machine) |
/// | In-room event before our request event is recorded | buffered in `requested`, replayed when recorded |
/// | Both sides start the same method | the start from the larger user ID, then device ID, is ignored |
/// | Both start different methods | cancel `m.unexpected_message` |
/// | A device starts another attempt while one with it is open | every open attempt with it cancels `m.unexpected_message` (`repeatedAttempt`) |
/// | A request nobody answered by its prompt deadline | `done(.timedOut)`, nothing sent |
/// | No progress for 10 minutes, or 10 minutes since the flow began | `done(.timedOut)` and `m.timeout` |
/// | One of our in-room events failed for good before the keys were verified | `done(.failed(.notSent))`, nothing sent |
/// | One own device accepts a fan-out request | the others get `m.accepted` |
/// | User declines | `m.user` to every device asked |
/// | A start to accept (a request-less one the user accepts, or one received in `ready`), the user's SAS start or QR scan, or the peer's `m.reciprocate.v1`, its peer device not listed while a query of its user's list is due | the step is held until that query is answered |
/// | A `ready` from a device the store does not list | the peer's list is marked due, as a received request marks it |
/// | The code a ready flow shows, a key its mode needs not stored | no code (never mode 0x02 from a device that trusts the master key); built when a query of the peer's list is answered with the key |
/// | Starting SAS | needs a user action on this side (`startSas`, `accept`); never automatic |
///
/// Unknown flow IDs and request age are decided before a flow exists (`VerificationService`).
///
/// ```swift
/// let next = VerificationMachine.transition(phase, .message(ready), context: context)
/// ```
package enum VerificationMachine {
    /// The methods Fabric implements and advertises: SAS, and QR in both directions.
    package static let supportedMethods: [VerificationMethod] = [.sasV1, .qrCodeShowV1, .qrCodeScanV1, .reciprocateV1]

    /// Returns the next phase and the effects for one input in one phase.
    package static func transition(
        _ phase: VerificationPhase, _ input: VerificationInput, context: VerificationContext
    ) -> VerificationTransition {
        switch input {
        case .message(let message):
            return receive(message, in: phase, context: context)
        case .action(let action):
            return perform(action, in: phase, context: context)
        case .signaturesConfirmed(let targets):
            return signaturesConfirmed(targets, in: phase, context: context)
        case .signaturesFailed(let failure):
            guard case .confirmingSignatures = phase else {
                guard case .awaitingSecrets(let pending) = phase, case .uploading = pending.selfSignature else {
                    return .ignoring(phase, .notApplicable)
                }
                return .moving(to: .done(.failed(failure)))
            }
            return .moving(to: .done(.failed(failure)))
        case .secretStored(let name):
            return secretStored(name, in: phase)
        case .deadlinePassed:
            return deadlinePassed(phase, context: context)
        case .sendFailed(let reason):
            return sendFailed(reason, in: phase)
        case .repeatedAttempt:
            return repeatedAttempt(in: phase, context: context)
        case .deviceListAnswered:
            return deviceListAnswered(in: phase, context: context)
        }
    }

    /// The peer device started another attempt while this one is open (spec "Key verification framework": "When the
    /// same device attempts to initiate multiple verification attempts, the recipient should cancel all attempts with
    /// that device"): a flow whose keys are not verified yet cancels with `m.unexpected_message`, the spec naming no
    /// code; one already past the checks keeps its result.
    private static func repeatedAttempt(in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        switch phase {
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld:
            return cancelling(.unexpectedMessage, cause: .repeatedAttempt, in: phase, context: context)
        case .confirmingSignatures, .awaitingSecrets:
            return .ignoring(phase, .notApplicable)
        case .done:
            return .ignoring(phase, .flowClosed)
        }
    }

    /// One of our in-room events did not go out: an open flow cannot continue without it and fails, without a
    /// cancellation the same chat could not carry either; once the keys are verified a lost event changes nothing.
    private static func sendFailed(_ reason: TerminalReason, in phase: VerificationPhase) -> VerificationTransition {
        switch phase {
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld:
            return .moving(to: .done(.failed(.notSent(reason))))
        case .confirmingSignatures, .awaitingSecrets:
            return .ignoring(phase, .notApplicable)
        case .done:
            return .ignoring(phase, .flowClosed)
        }
    }

    /// A peer message.
    private static func receive(_ message: PeerMessage, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        guard message.sender == context.flow.peerUser else {
            return .ignoring(phase, .foreignSender)
        }
        if let device = message.device, let fixed = context.flow.peerDevice, device != fixed {
            return .ignoring(phase, .foreignSender)
        }
        guard phase.isOpen else {
            return .ignoring(phase, .flowClosed)
        }
        switch message.body {
        case .cancel(let cancel):
            return cancelled(by: cancel.code.resolved, in: phase, context: context)
        case .done:
            return .ignoring(phase, .notApplicable)
        case .request, .ready, .start, .accept, .key, .mac:
            break
        }
        switch phase {
        case .requested(let request):
            return receiveRequested(message, request: request, context: context)
        case .ready(let ready):
            return receiveReady(message, ready: ready, context: context)
        case .sasNegotiating(let negotiation):
            return receiveNegotiating(message, negotiation: negotiation, in: phase, context: context)
        case .sasComparing(let display):
            // A second message of the comparison's own steps (another key, or a MAC after the one kept) never cancels a
            // comparison the user is looking at: the codes shown are the first key's, and the first MAC is the one the
            // confirmation checks. An exact repeat never reaches here (`VerificationFlowState`).
            switch message.body {
            case .mac(let mac) where display.earlyMac == nil:
                return .moving(
                    to: .sasComparing(SasDisplay(agreement: display.agreement, theirKey: display.theirKey, codes: display.codes, earlyMac: mac)))
            case .mac, .key:
                return .ignoring(phase, .notApplicable)
            case .request, .ready, .start, .accept, .done, .cancel:
                return unexpected(in: phase, context: context)
            }
        case .sasConfirmed(let confirmation):
            switch message.body {
            case .mac(let mac):
                return checkMac(mac, agreement: confirmation.agreement, theirKey: confirmation.theirKey, context: context)
            case .key:
                // Another key of the exchange whose codes the user already confirmed: the confirmation stands.
                return .ignoring(phase, .notApplicable)
            case .request, .ready, .start, .accept, .done, .cancel:
                return unexpected(in: phase, context: context)
            }
        case .qrExchanging, .qrHeld:
            return unexpected(in: phase, context: context)
        case .confirmingSignatures, .awaitingSecrets, .done:
            return .ignoring(phase, .notApplicable)
        }
    }

    /// A user action.
    private static func perform(_ action: VerificationAction, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        switch (action, phase) {
        case (.accept, .requested(let request)):
            return accept(request, context: context)
        case (.startSas, .ready(let ready)):
            return startSas(ready, context: context)
        case (.confirmSas, .sasComparing(let display)):
            return confirmSas(display, context: context)
        case (.rejectSas, .sasComparing):
            return cancelling(.mismatchedSas, cause: .codesDiffer, in: phase, context: context)
        case (.scanQR(let bytes), .ready(let ready)):
            return scanned(bytes, ready: ready, context: context)
        case (.confirmQRScanned, .qrExchanging(let exchange)):
            return confirmScan(exchange, context: context)
        case (.retrySecretTransfer, .done(.verifiedWithoutSecrets(let missing))):
            return retrySecrets(missing, context: context)
        case (.cancel, .awaitingSecrets(let pending)):
            return .moving(to: .done(.verifiedWithoutSecrets(missing: pending.missing)))
        case (.cancel, .requested(let request)) where request.origin == .awaitingOwnRequest:
            return .moving(to: .done(.cancelled(by: .local(.user), code: .user)))
        case (.cancel, .requested), (.cancel, .ready), (.cancel, .sasNegotiating), (.cancel, .sasComparing),
            (.cancel, .sasConfirmed), (.cancel, .qrExchanging), (.cancel, .qrHeld):
            return cancelling(.user, cause: .user, in: phase, context: context)
        case (.accept, _), (.startSas, _), (.confirmSas, _), (.rejectSas, _), (.scanQR, _), (.confirmQRScanned, _),
            (.retrySecretTransfer, _), (.cancel, _):
            return .ignoring(phase, phase.isOpen ? .notApplicable : .flowClosed)
        }
    }

    /// The peer cancelled: an open flow ends cancelled by the peer; a flow whose keys are already verified keeps
    /// its result (the peer's own checks of us do not undo ours). An initiator whose to-device fan-out has not
    /// been answered tells the other devices asked (`m.user`).
    private static func cancelled(by code: VerificationCancelCode, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        switch phase {
        case .confirmingSignatures, .awaitingSecrets, .done:
            return .ignoring(phase, .notApplicable)
        case .requested(let request) where context.flow.role == .initiator && !request.targets.isEmpty:
            let notice = VerificationBody.cancel(VerificationCancel(code: .user, reason: "Declined on another device"))
            return .moving(to: .done(.cancelled(by: .peer, code: code)), [.send(notice, to: .devices(request.targets))])
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld:
            return .moving(to: .done(.cancelled(by: .peer, code: code)))
        }
    }

    /// This device cancels with `code` because of `cause`: the cancellation goes to the peer (or every device asked)
    /// and the flow ends cancelled locally with that cause.
    static func cancelling(
        _ code: VerificationCancelCode, cause: LocalCancelCause, in phase: VerificationPhase, context: VerificationContext
    ) -> VerificationTransition {
        .moving(
            to: .done(.cancelled(by: .local(cause), code: code)),
            [.send(.cancel(VerificationCancel(code: code, reason: reason(for: code))), to: recipients(in: phase, context: context))])
    }

    /// A message that does not fit the phase: `m.unexpected_message`.
    static func unexpected(in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        cancelling(.unexpectedMessage, cause: .protocolViolation, in: phase, context: context)
    }

    /// Who the flow's events go to now: every device asked while a to-device fan-out is unanswered, else the
    /// peer.
    static func recipients(in phase: VerificationPhase, context: VerificationContext) -> MessageRecipients {
        if case .requested(let request) = phase, context.flow.peerDevice == nil, !request.targets.isEmpty {
            return .devices(request.targets)
        }
        return .peer
    }

    /// The deadline passed: a request's prompt deadline, 10 minutes without progress, or 10 minutes since the flow
    /// began (S9). A request this device was asked for and never answered ends without a word to the requester (the
    /// spec only dismisses the prompt); a placeholder never sends anything.
    private static func deadlinePassed(_ phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        switch phase {
        case .requested(let request):
            switch (context.flow.role, request.origin) {
            case (.responder, _), (_, .awaitingOwnRequest):
                return .moving(to: .done(.timedOut))
            case (.initiator, _):
                return timingOut(phase, context: context)
            }
        case .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld:
            return timingOut(phase, context: context)
        case .confirmingSignatures:
            return .ignoring(phase, .notApplicable)
        case .awaitingSecrets(let pending):
            if case .uploading = pending.selfSignature {
                return .ignoring(phase, .notApplicable)
            }
            return .moving(to: .done(.verifiedWithoutSecrets(missing: pending.missing)))
        case .done:
            return .ignoring(phase, .flowClosed)
        }
    }

    /// Ends the flow timed out and tells the peer (`m.timeout`).
    private static func timingOut(_ phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        .moving(
            to: .done(.timedOut),
            [.send(.cancel(VerificationCancel(code: .timeout, reason: reason(for: .timeout))), to: recipients(in: phase, context: context))])
    }

    /// The human-readable reason sent with a cancellation code.
    private static func reason(for code: VerificationCancelCode) -> String {
        switch code {
        case .user: "The user cancelled the verification"
        case .timeout: "The verification timed out"
        case .unknownTransaction: "Unknown verification"
        case .unknownMethod: "No common verification method"
        case .unexpectedMessage: "Unexpected verification message"
        case .keyMismatch: "The keys did not match"
        case .userMismatch: "Unexpected user"
        case .invalidMessage: "Invalid verification message"
        case .accepted: "Accepted on another device"
        case .mismatchedCommitment: "The key commitment did not match"
        case .mismatchedSas: "The short authentication strings did not match"
        case .unknown: "Cancelled"
        }
    }
}
