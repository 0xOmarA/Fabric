internal import FabricAPI
internal import FabricAccount
internal import FabricCore
package import FabricStore
package import FabricSync
internal import FabricWork

/// The identity session's reads and writes of the account store in its owner (EI 1.37): the selection and the
/// accepted terms with their pending edits laid over, the sealed tokens and the lookup consent of `identity_session`,
/// and the shared-document edits of `m.identity_server` and `m.accepted_terms`, queued as durable intents with their
/// local echo in the transaction that records them.
///
/// Reads go through the lease's reader pool, which holds the sealing key; writes through its fenced writer with the
/// process's commit context. A store failure becomes `IdentityAccessFailure.storeUnavailable` for the caller.
package struct IdentitySessionStorage: Sendable {
    /// The lease's readers.
    private let readers: ReaderPool
    /// The lease's writer.
    private let writer: FencedWriter
    /// The commit context of the next write.
    private let context: @Sendable () -> CommitContext
    /// Queues shared-document edits.
    private let documents: SharedDocumentImport

    /// Storage over `readers` and `writer`, writing with `context`'s contexts and queuing edits through `documents`.
    package init(readers: ReaderPool, writer: FencedWriter, context: @escaping @Sendable () -> CommitContext, documents: SharedDocumentImport) {
        self.readers = readers
        self.writer = writer
        self.context = context
        self.documents = documents
    }

    /// The identity server selection now.
    func selection() async throws(IdentityAccessFailure) -> IdentityServerSelection {
        try await read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }
    }

    /// The accepted policy URLs now.
    func acceptedTerms() async throws(IdentityAccessFailure) -> [String] {
        try await read { snapshot throws(StoreFailure) in try AcceptedTermsDocument.accepted(in: snapshot) }
    }

    /// The token held for `server`.
    func token(at server: IdentityServerURL) async throws(IdentityAccessFailure) -> StoredIdentityToken {
        try await read { snapshot throws(StoreFailure) in try IdentitySessionRecord.token(for: server, in: snapshot) }
    }

    /// Every token held for a server other than `kept`.
    func tokens(otherThan kept: IdentityServerURL?) async throws(IdentityAccessFailure) -> [HeldIdentityToken] {
        try await read { snapshot throws(StoreFailure) in try IdentitySessionRecord.tokens(otherThan: kept, in: snapshot) }
    }

    /// The clear-text lookup consent of `server`.
    func unhashedConsent(at server: IdentityServerURL) async throws(IdentityAccessFailure) -> UnhashedLookupConsent {
        try await read { snapshot throws(StoreFailure) in try IdentitySessionRecord.unhashedConsent(for: server, in: snapshot) }
    }

    /// Stores `token` for `server`.
    func store(_ token: IdentityAccessToken, at server: IdentityServerURL) async throws(IdentityAccessFailure) {
        try await write { txn throws(StoreFailure) in try IdentitySessionRecord.store(token, for: server, in: &txn) }
    }

    /// Forgets the token stored under `serverText`.
    func forget(serverText: String) async throws(IdentityAccessFailure) {
        try await write { txn throws(StoreFailure) in try IdentitySessionRecord.forget(serverText: serverText, in: &txn) }
    }

    /// Records the clear-text lookup consent of `server`.
    func recordUnhashedConsent(at server: IdentityServerURL) async throws(IdentityAccessFailure) {
        try await write { txn throws(StoreFailure) in try IdentitySessionRecord.recordUnhashedConsent(for: server, in: &txn) }
    }

    /// Queues `edit` as a shared-document edit intent with its echo, in one transaction.
    func edit(_ edit: SharedDocumentEdit, trace: TraceID) async throws(IdentityAccessFailure) {
        let keyed: KeyedDocumentEdit
        do {
            keyed = try KeyedDocumentEdit(edit)
        } catch {
            throw .storeUnavailable
        }
        let documents = documents
        try await write { txn throws(StoreFailure) in
            _ = try documents.enqueue(keyed, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: trace), in: &txn)
        }
    }

    /// Runs `body` on a fresh snapshot.
    private func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value)
        async throws(IdentityAccessFailure) -> Value
    {
        do {
            return try await readers.read(body).value
        } catch {
            throw .storeUnavailable
        }
    }

    /// Runs `body` in one transaction of the owner's writer.
    private func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value)
        async throws(IdentityAccessFailure) -> Value
    {
        do {
            return try await writer.write(.commandImport(TraceID.random()), context: context(), body).value
        } catch {
            throw .storeUnavailable
        }
    }
}
