package import FabricCore
package import FabricStore
package import FabricWork

/// Wakes the share completion of every room session that owes a user its key once a device query answered that user
/// (EI 1.17, C31): a send that stopped waiting for a recipient's device list made it a deferred recipient, with an
/// `m.no_olm` notice and the promise of the key from its recorded index when its list arrives. The completion the send
/// queued runs after the query loop's next answer, which may answer other users only (the loop takes users in
/// batches, and a list marked dirty while its query was in flight goes in the next one); this hook queues one more
/// completion when the answer that does name the user is applied, so the key follows that answer, with no further send.
///
/// One completion per session at a time: the idempotency key names the session, and a live completion reads the
/// lists again when it runs. A completion plans as the room's next send does (`.roomEvent`): it shares the session
/// with the devices the room's members and the sharing policy allow, never more.
///
/// ```swift
/// try kinds.register(QueryKeysKind(..., answers: ListAnswerFanOut([verification, DeferredShareWake(creator: creator)])))
/// ```
package struct DeferredShareWake: DeviceListAnswers {
    /// Creates the completion intents; its registry holds `CompleteSharesKind`.
    private let creator: IntentCreator

    /// A wake creating its completions through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues a completion of each session that holds one of `users` as a deferred recipient.
    package func deviceListsAnswered(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) {
        var woken: Set<String> = []
        for user in users {
            guard case .interned(let nid) = try txn.lookup(user) else {
                continue
            }
            // A device of the user may be cross-signed now: the refused ones are caught up by the next batches (EI 1.18).
            try ShareCatchUp.mark([nid], in: &txn)
            for owed in try DeferredRecipientStore.sessions(awaiting: nid, in: txn) where woken.insert(owed.session).inserted {
                guard let session = try? MegolmSessionId(owed.session), case .interned(let room) = try txn.identifier(of: owed.room) else {
                    continue
                }
                _ = try creator.insert(
                    NewIntent<CompleteSharesKind>(
                        id: IntentID.random(), payload: CompleteSharesPayload(room: room, session: session, purpose: .roomEvent),
                        key: IdempotencyKey(kind: CompleteSharesKind.id, naturalText: "deferred|" + owed.session), source: .internalWork,
                        dependencies: [], trace: TraceID.random()),
                    in: &txn)
            }
        }
    }
}

/// Tells several components of one device query's answer, in order.
package struct ListAnswerFanOut: DeviceListAnswers {
    /// The components.
    private let components: [any DeviceListAnswers]

    /// A fan-out to `components`.
    package init(_ components: [any DeviceListAnswers]) {
        self.components = components
    }

    /// Tells each component.
    package func deviceListsAnswered(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) {
        for component in components {
            try component.deviceListsAnswered(users, in: &txn)
        }
    }
}
