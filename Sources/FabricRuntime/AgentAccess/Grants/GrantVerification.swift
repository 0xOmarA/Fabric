package import FabricCore
internal import FabricJSON
internal import FabricStore
internal import os

/// Why the module's grants are refused as a whole (agent access 4.3, "When the anchor does not authenticate"): every
/// grant of the module is refused until the user reviews them in the app, which rewrites and re-anchors.
package enum AnchorProblem: Sendable, Hashable {
    /// The anchor item could not be read.
    case unreadable(GrantAnchorFailure)
    /// The item is missing while grant rows exist.
    case missing
    /// The item's value is not a list of entries.
    case malformed
    /// An account with grant rows has no entry.
    case noEntry(AccountKey)
    /// An account's grant rows match neither its current nor its next entry.
    case mismatch(AccountKey)
}

/// What the grant set reads as (agent access 4.3, 4.6).
package enum GrantSetReading: Sendable, Hashable {
    /// Agent access is turned off: no grant is in effect (the grants are kept).
    case accessOff
    /// The registry could not be read: no grant is in effect until it can.
    case registryUnreadable
    /// The anchor does not authenticate the rows: every grant is refused ("Approvals need review").
    case anchorUnverified(AnchorProblem)
    /// The verified grants.
    case verified(VerifiedGrantSet)
}

/// A grant row whose body did not open (agent access 4.3): ignored, logged as a fault, and shown in Settings as
/// "Approval damaged. Approve again."
package struct DamagedGrant: Sendable, Hashable {
    /// The client the row names.
    package let client: ClientKey
    /// The account the row names.
    package let account: AccountKey

    /// A damaged row of `client` on `account`.
    package init(client: ClientKey, account: AccountKey) {
        self.client = client
        self.account = account
    }
}

/// The grants that verified, with the clients the user decided on (agent access 4.3).
package struct VerifiedGrantSet: Sendable, Hashable {
    /// The module generation they were read at.
    package let generation: Int64
    /// The clients whose rows decode, by key (computed from each row's code, never read from a key column).
    package let clients: [ClientKey: AccessClientRecord]
    /// Each approved client's verified grants, in account order.
    package let grants: [ClientKey: [VerifiedGrant]]
    /// Rows whose bodies did not open.
    package let damaged: [DamagedGrant]
    /// Accounts whose sealing key cannot be read now: their grants are not in effect until it can.
    package let keyUnavailable: Set<AccountKey>

    /// The verified grant of `client` on `account`.
    package func grant(of client: ClientKey, on account: AccountKey) -> VerifiedGrant? {
        grants[client]?.first { $0.account == account }
    }
}

/// Checks the module's rows against the anchor and opens their bodies (agent access 4.3): the one place either role
/// decides which grants are in effect.
package enum GrantVerifier {
    /// The grant set of `snapshot` under the anchor `anchor` and each account's key from `sealing`.
    ///
    /// The checks, in order: every account with grant rows needs an anchor entry that authenticates its sorted rows
    /// (current or next), otherwise every grant of the module is refused; an account whose key cannot be read is set
    /// aside; each body must open under its account's key with its own row's client, account and generation bound; a
    /// grant counts only for a client whose row is `approved` and whose key, recomputed from its code, is the row's.
    package static func verify(
        _ snapshot: AccessRegistrySnapshot, anchor: Result<GrantAnchorContents, GrantAnchorFailure>, sealing: any AccountSealingSource
    ) -> GrantSetReading {
        let byAccount = Dictionary(grouping: snapshot.grants, by: \.account)
        var unavailable: Set<AccountKey> = []
        if !byAccount.isEmpty {
            let entries: [AccountKey: GrantAnchorEntry]
            switch anchor {
            case .failure(let failure): return .anchorUnverified(.unreadable(failure))
            case .success(.missing): return .anchorUnverified(.missing)
            case .success(.unreadable): return .anchorUnverified(.malformed)
            case .success(.present(let present)): entries = present
            }
            for account in byAccount.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard let rows = byAccount[account] else {
                    continue
                }
                guard let entry = entries[account] else {
                    return .anchorUnverified(.noEntry(account))
                }
                let keys = AccessKeyring(account: account, source: sealing)
                do {
                    guard try GrantSetDigest.authenticates(rows, entry: entry, keys: keys) else {
                        return .anchorUnverified(.mismatch(account))
                    }
                } catch {
                    unavailable.insert(account)
                }
            }
        }
        var clients: [ClientKey: AccessClientRecord] = [:]
        for record in snapshot.clients {
            clients[record.identity.key] = record
        }
        var grants: [ClientKey: [VerifiedGrant]] = [:]
        var damaged: [DamagedGrant] = []
        for row in snapshot.grants where !unavailable.contains(row.account) {
            let keys = AccessKeyring(account: row.account, source: sealing)
            guard let body = open(row, keys: keys) else {
                Log.agentAccess.fault("an agent-access grant body did not authenticate; it is ignored")
                damaged.append(DamagedGrant(client: row.client, account: row.account))
                continue
            }
            guard clients[row.client]?.decision == .approved else {
                continue
            }
            grants[row.client, default: []].append(VerifiedGrant(client: row.client, account: row.account, generation: row.generation, body: body))
        }
        for (client, list) in grants {
            grants[client] = list.sorted { $0.account.rawValue < $1.account.rawValue }
        }
        return .verified(
            VerifiedGrantSet(generation: snapshot.generation, clients: clients, grants: grants, damaged: damaged, keyUnavailable: unavailable))
    }

    /// The body of `row` opened under `keys`, or `nil` when it does not authenticate or decode.
    static func open(_ row: StoredGrantRow, keys: AccessKeyring) -> GrantBody? {
        guard let plaintext = try? keys.unseal(SealedBlob(bytes: row.body), column: .grantBody, rowKey: row.bodyRowKey),
            let document = try? JSONDocument.parse(plaintext), let body = try? GrantBody(json: document.root)
        else {
            return nil
        }
        return body
    }

    /// The sealed body of `body` for the row `key` under `keys`.
    static func seal(_ body: GrantBody, for key: StoredGrantRowKey, keys: AccessKeyring) throws(StoreFailure) -> [UInt8] {
        try keys.seal(body.jsonValue().encoded(), column: .grantBody, rowKey: key.rowKey).bytes
    }
}
