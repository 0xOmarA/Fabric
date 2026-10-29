package import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import FabricWork

/// Which identity server the account uses, read from the store (EI 1.37; client-server-api "Identity server account
/// data"): the `m.identity_server` account data with the account's own pending edit of it laid over, never a network
/// read, so the Settings pane and the identity question can show it at once.
///
/// - Until the skeleton sync finished (the stream has a token), account data is not known to be complete, and the spec
///   asks clients to "refrain from making requests to any identity server until the presence of `m.identity_server` is
///   confirmed as (not) present": `.notYetKnown`.
/// - The event absent, `{}` (deleted) or without `base_url`: `.unanswered`. The spec's default would be the server
///   `.well-known` names; owner decision 8 has Fabric ask once instead, the first time an email or phone feature is
///   used, naming that server as the recommendation, and write the answer, so nothing is ever sent before the user
///   chose and the default is never written on the user's behalf.
/// - `"base_url": null`: `.disabled`, every identity feature off and no identity request.
/// - A URL text that is an `https` identity server URL: `.server`; any other value: `.misconfigured`, which sends
///   nothing either.
///
/// ```swift
/// let selection = try await readers.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }.value
/// ```
package enum IdentityServerSelection: Sendable, Equatable {
    /// The account data is not known to be complete yet.
    case notYetKnown
    /// The user has not chosen: the identity question is asked before the first identity request.
    case unanswered
    /// This identity server.
    case server(IdentityServerURL)
    /// No identity server: identity features are off.
    case disabled
    /// `base_url` names no usable identity server (not an `https` URL, or not a string).
    case misconfigured

    /// The selection a snapshot (or the writer's transaction) holds.
    package static func read<Store: SharedDocumentReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> IdentityServerSelection {
        guard try store.query(StreamingPosition.count, NoBindings()).first == 1 else {
            return .notYetKnown
        }
        let synced: LatestDocument
        switch try store.query(IdentityServerDocument.content, NoBindings()).first {
        case .none: synced = .absent
        case .some(let bytes): synced = .present(try Self.storedObject(bytes))
        }
        let key: SharedDocumentKey
        do {
            key = .globalAccountData(try EventType("m.identity_server"))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.identity_server is not an event type"))
        }
        return selection(of: try SharedDocumentPending.overlaid(key, synced: synced, in: store))
    }

    /// The selection a document states.
    static func selection(of document: LatestDocument) -> IdentityServerSelection {
        guard case .present(let object) = document,
            let content = try? IdentityServerContent(json: JSONDocument.parse(JSONValue.object(object).encoded()).root)
        else {
            return .unanswered
        }
        switch content.setting {
        case .unset:
            return .unanswered
        case .disabled:
            return .disabled
        case .server(let text):
            guard let server = try? IdentityServerURL(validating: text) else {
                return .misconfigured
            }
            return .server(server)
        case .malformed:
            return .misconfigured
        }
    }

    /// The stored content's object; bytes that no longer parse as an object are store damage.
    static func storedObject(_ bytes: [UInt8]) throws(StoreFailure) -> JSONObject {
        do {
            return try JSONObject(json: try JSONDocument.parse(bytes).root)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "account_data.content", defect: .undecodableJSON))
        }
    }
}

/// Whether the stream has a token: the skeleton sync, which delivers every global account-data event, has finished.
private enum StreamingPosition: StoreQuery {
    /// The count of streaming rows: 0 or 1.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM sync_position WHERE id = 1 AND token IS NOT NULL" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored content of `m.identity_server`.
private enum IdentityServerDocument: StoreQuery {
    /// The content bytes.
    case content

    /// No parameters.
    typealias Bindings = NoBindings
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = 'm.identity_server'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The policy URLs the user accepted at identity servers (`m.accepted_terms.accepted`), with the account's own pending
/// edit of it laid over, which the terms step subtracts from what an identity server asks (EI 1.37).
package enum AcceptedTermsDocument {
    /// The accepted URLs a snapshot (or the writer's transaction) holds; none when the event is absent or its
    /// `accepted` is not a list of strings.
    package static func accepted<Store: SharedDocumentReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [String] {
        let synced: LatestDocument
        switch try store.query(AcceptedTermsContentQuery.content, NoBindings()).first {
        case .none: synced = .absent
        case .some(let bytes): synced = .present(try IdentityServerSelection.storedObject(bytes))
        }
        let key: SharedDocumentKey
        do {
            key = .globalAccountData(try EventType("m.accepted_terms"))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.accepted_terms is not an event type"))
        }
        guard case .present(let object) = try SharedDocumentPending.overlaid(key, synced: synced, in: store),
            let content = try? AcceptedTermsContent(json: JSONDocument.parse(JSONValue.object(object).encoded()).root)
        else {
            return []
        }
        return content.accepted ?? []
    }
}

/// The stored content of `m.accepted_terms`.
private enum AcceptedTermsContentQuery: StoreQuery {
    /// The content bytes.
    case content

    /// No parameters.
    typealias Bindings = NoBindings
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = 'm.accepted_terms'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
