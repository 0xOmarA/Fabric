package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// Publishes the user's own receipts, read marker and marked-unread flag (DC 11.5, 12.1 `sync.publishMarker`).
///
/// Steps: `prepare` (local, freezing) reads the newest desired value (the outbox row, or the local
/// `m.marked_unread` document) and freezes the request; `send` issues `POST /receipt`, `POST /read_markers` or
/// `PUT` room account data, all value-idempotent, so a lost response is resent with the same bytes; recording
/// sets the outbox's acknowledged position and goes back to `prepare` when a newer value arrived meanwhile.
/// The lane is independent, so a stuck message send never delays a receipt, and the profile is `mustSucceed`.
/// A failed intent never blocks the next command for the same marker: the idempotency key is unique only
/// among live rows (backbone 4.2 `intent_live_key`, attack R3-INTEGRITY-06).
///
/// ```swift
/// var kinds = IntentKindRegistry()
/// try kinds.register(PublishMarkerKind(account: account, accountKey: key, sender: coordinator))
/// ```
package struct PublishMarkerKind: IntentKind {
    /// `sync.publishMarker`.
    package static let id = IntentKindID("sync.publishMarker")
    /// Receipts must eventually reach the server.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = PublishMarkerStep.prepare
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent only.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The account's user.
    private let account: UserId
    /// The account the requests are sent for.
    private let accountKey: AccountKey
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind sending for `account` through `sender`.
    package init(account: UserId, accountKey: AccountKey, sender: any RequestSender) {
        self.account = account
        self.accountKey = accountKey
        self.sender = sender
    }

    /// `prepare` freezes; `send` is one value-idempotent request.
    package func placement(of step: PublishMarkerStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.freezesRequest)
        case .send: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: PublishMarkerPayload) -> Lane {
        .independent
    }

    /// Freezes the newest desired value; nothing desired (an outbox row that never existed) ends the intent.
    package func runLocal(_ step: PublishMarkerStep, _ payload: PublishMarkerPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PublishMarkerStep, PublishMarkerPayload>
    {
        switch step {
        case .send:
            return .failed(.localFault)
        case .prepare:
            switch try MarkerDesire.read(payload, account: account, in: txn) {
            case .nothing: return .succeeded
            case .desired(let frozen): return .next(.send, payload.freezing(frozen))
            }
        }
    }

    /// Issues the frozen request.
    package func runRemote(_ step: PublishMarkerStep, _ payload: PublishMarkerPayload, trace: TraceID) async throws(RemoteFailure)
        -> PublishedMarker
    {
        guard case .send = step, case .frozen(let frozen) = payload.request else {
            throw .classified(.localFault)
        }
        let options = SendOptions(trace: trace)
        let scope = RequestScope.account(accountKey)
        do {
            switch (payload.target, frozen) {
            case (.receipt(let kind, let thread), .event(let event)):
                let receiptType: PostReceiptReceiptType =
                    switch kind {
                    case .read: .mRead
                    case .readPrivate: .mReadPrivate
                    }
                _ = try await sender.send(
                    PostReceipt(
                        roomId: payload.room, receiptType: receiptType, eventId: event,
                        request: PostReceiptRequest(threadId: thread.wireThreadID)),
                    scope: scope, options: options)
            case (.fullyRead, .event(let event)):
                _ = try await sender.send(
                    SetReadMarker(roomId: payload.room, request: SetReadMarkerRequest(mFullyRead: event.rawValue)), scope: scope,
                    options: options)
            case (.markedUnread, .flag(let value)):
                let content = JSONObject(members: [JSONObject.Member(key: "unread", value: .bool(value == .unread))])
                _ = try await sender.send(
                    SetAccountDataPerRoom(userId: account, roomId: payload.room, type: AccountDataTypes.markedUnread, content: content),
                    scope: scope, options: options)
            case (.markedUnread, .unreadFrom(let from)):
                let content = JSONObject(members: [
                    JSONObject.Member(key: "unread", value: .bool(true)),
                    JSONObject.Member(key: MarkedUnreadContent.unreadFromKey, value: .string(from.rawValue)),
                ])
                _ = try await sender.send(
                    SetAccountDataPerRoom(userId: account, roomId: payload.room, type: AccountDataTypes.markedUnread, content: content),
                    scope: scope, options: options)
            case (.receipt, .flag), (.fullyRead, .flag), (.markedUnread, .event), (.receipt, .unreadFrom), (.fullyRead, .unreadFrom):
                throw RemoteFailure.classified(.localFault)
            }
        } catch let failure as NetworkFailure {
            throw RemoteFailure(failure)
        } catch let failure as RemoteFailure {
            throw failure
        } catch {
            throw .classified(.localFault)
        }
        return PublishedMarker()
    }

    /// Records the acknowledged value; a newer desired value sends again.
    package func record(
        _ step: PublishMarkerStep, _ response: PublishedMarker, _ payload: PublishMarkerPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<PublishMarkerStep, PublishMarkerPayload> {
        guard case .frozen(let frozen) = payload.request else {
            return .failed(.localFault)
        }
        switch try MarkerDesire.acknowledge(frozen, payload: payload, account: account, in: &txn) {
        case .upToDate: return .succeeded
        case .newerDesired: return .next(.prepare, payload.thawed())
        }
    }

    /// Every definitive rejection (an unknown event, a forbidden room) is a failure; the next command for the
    /// marker creates a new intent.
    package func interpret(_ rejection: ErrorCode, at step: PublishMarkerStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the response proves the effect and the request is idempotent.
    package func verify(_ step: PublishMarkerStep, _ payload: PublishMarkerPayload, trace: TraceID) async
        -> VerificationOutcome<PublishedMarker>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: PublishMarkerStep, _ payload: PublishMarkerPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The newest value again, never the frozen one: a retry (after a rate limit's wait, a lost answer) goes back to
    /// `prepare`, so a receipt refused while the user read further publishes the newer one only, and a limited server
    /// gets one request, not the refused one and then the newer.
    package func resumption(of step: PublishMarkerStep) -> Resumption<PublishMarkerStep> {
        .rebaseFrom(.prepare)
    }
}

/// The classified meaning of a network failure for a remote step (backbone 5.1, 4.6).
extension RemoteFailure {
    /// The failure of a request that failed with `failure`. A definitive rejection carries the server's code;
    /// an interactive-auth challenge, which no marker request can satisfy, is permanent; a locked or suspended
    /// account parks the intent `accountRestricted` (CR-W0-17); a cancellation is an unknown outcome, retried with
    /// the same bytes. A connectivity failure FabricNet classified from a request that never started (no path, a name
    /// that did not resolve, a refused connection, a TLS failure or a connect timeout, read from URLSession's task
    /// metrics) is `notSent`: no byte of it was written, which keeps a frozen send cancellable. A lost answer
    /// (`lostAfterSend`) or a network change (`networkChanged`, which may cut a request already written) is not.
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected(let kind, _):
            self = kind.errorCode.map(RemoteFailure.rejected) ?? .classified(.permanent)
        case .interactiveAuthRequired:
            self = .classified(.permanent)
        case .authentication(.accountRestricted):
            self = .needsUser(.accountRestricted)
        case .connectivity(.noPath), .connectivity(.dns), .connectivity(.refused), .connectivity(.tls), .connectivity(.connectTimeout):
            self = .notSent(failure.failureClass ?? .outcomeUnknown)
        case .connectivity(.lostAfterSend), .connectivity(.networkChanged), .outcomeUnknown, .rateLimited, .serverUnavailable,
            .authentication, .protocolViolation, .cancelled, .localFault:
            self = .classified(failure.failureClass ?? .outcomeUnknown)
        }
    }
}

/// Error kinds as the codes intents record.
extension MatrixErrorKind {
    /// The kind's code, when it has one; a kind without a code (no Matrix body, an OAuth error) has none, and
    /// the engine reads its permanent failure as `M_UNKNOWN`.
    var errorCode: ErrorCode? {
        switch self {
        case .unrecognizedCode(let code): code
        default: specCode.flatMap { try? ErrorCode($0) }
        }
    }
}
