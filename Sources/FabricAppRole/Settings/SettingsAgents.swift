package import FabricCore
package import FabricAccount
internal import FabricPlatform
package import FabricRuntime
package import FabricStore
package import FabricUI
internal import os

/// Agent access as Settings › Agents reads and writes it (3.24.13): this Mac's preference, and the apps that use Fabric,
/// pending requests first.
@MainActor
package struct SettingsAgentParts {
    /// The preference now.
    package let access: () async -> AgentAccessState
    /// Keeps the preference; whether it was kept.
    package let keepAccess: (Bool) async -> Bool
    /// The apps for the signed-in accounts.
    package let apps: ([AccountKey]) async -> AgentAppsState

    /// Parts of their closures.
    package init(
        access: @escaping () async -> AgentAccessState, keepAccess: @escaping (Bool) async -> Bool, apps: @escaping ([AccountKey]) async -> AgentAppsState
    ) {
        self.access = access
        self.keepAccess = keepAccess
        self.apps = apps
    }

    /// The parts over this Mac's preferences and the apps `reader` lists; without preferences (a process that opened none)
    /// the preference reads as unreadable and is never written.
    package static func over(_ preferences: DevicePreferences?, apps reader: AgentAppsReader?) -> SettingsAgentParts {
        SettingsAgentParts(
            access: {
                guard let preferences else {
                    return .unreadable
                }
                do {
                    return .known(try await preferences.agentAccess().serves)
                } catch {
                    Log.ui.error("agent access could not be read: \(String(describing: error), privacy: .public)")
                    return .unreadable
                }
            },
            keepAccess: { on in
                guard let preferences else {
                    return false
                }
                do {
                    try await preferences.setAgentAccess(on ? .on : .off)
                    return true
                } catch {
                    Log.ui.error("agent access could not be kept: \(String(describing: error), privacy: .public)")
                    return false
                }
            },
            apps: { accounts in await reader?.apps(for: accounts) ?? .unreadable })
    }
}

/// The apps of Settings › Agents (3.24.13, agent access 4.3): the agent's request rows as the app lists them under the
/// signed-in accounts' keys (a row no MAC verifies is a "Damaged request"), then the clients the user decided on, each
/// with what its verified grants allow.
nonisolated package struct AgentAppsReader: Sendable {
    /// The agent's store, which holds the request rows.
    let agentStore: AgentStatusStore
    /// The data root, whose registry holds the agent access module.
    let paths: FabricPaths
    /// The grant anchor's reader.
    let anchor: any GrantAnchorReading
    /// The accounts' sealing keys.
    let sealing: any AccountSealingSource

    /// A reader of their parts.
    package init(agentStore: AgentStatusStore, paths: FabricPaths, anchor: any GrantAnchorReading, sealing: any AccountSealingSource) {
        self.agentStore = agentStore
        self.paths = paths
        self.anchor = anchor
        self.sealing = sealing
    }

    /// The apps for `accounts`, or unreadable when the requests or the module cannot be read.
    package func apps(for accounts: [AccountKey]) async -> AgentAppsState {
        let requests: [StoredAccessRequest]
        let snapshot: AccessRegistrySnapshot
        do throws(StoreFailure) {
            requests = try await agentStore.accessRequests()
            snapshot = try await AgentAccessRegistry.open(paths, profile: .app).snapshot()
        } catch {
            Log.ui.error("the agent apps could not be read: \(String(describing: error), privacy: .public)")
            return .unreadable
        }
        let keyrings = accounts.map { AccessKeyring(account: $0, source: sealing) }
        let listing = AccessRequestReader.listing(of: requests, accounts: keyrings)
        let anchored: Result<GrantAnchorContents, GrantAnchorFailure>
        do throws(GrantAnchorFailure) {
            anchored = .success(try await anchor.contents())
        } catch {
            anchored = .failure(error)
        }
        let grants = GrantVerifier.verify(snapshot, anchor: anchored, sealing: sealing)
        return .listed(Self.rows(listing, clients: snapshot.clients, grants: grants))
    }

    /// The card's rows: verified requests, damaged requests, then the decided clients by name.
    static func rows(_ listing: [AccessRequestListing], clients: [AccessClientRecord], grants: GrantSetReading) -> [AgentAppRow] {
        var rows: [AgentAppRow] = []
        for entry in listing {
            if case .verified(let request) = entry {
                rows.append(AgentAppRow(id: request.code.text, name: request.identity.displayName, status: AgentsCopy.waiting, request: request.code.text))
            }
        }
        for entry in listing {
            if case .damaged(let key) = entry {
                rows.append(AgentAppRow(id: Self.hex(key), name: AgentsCopy.damagedRequest, status: AgentsCopy.damagedRequestStatus))
            }
        }
        for client in clients.sorted(by: { $0.identity.displayName < $1.identity.displayName }) {
            rows.append(AgentAppRow(id: Self.hex(client.identity.key), name: client.identity.displayName, status: Self.status(of: client, grants: grants)))
        }
        return rows
    }

    /// A decided client's line: what its verified grants allow; "Not allowed" for a refusal; "Approval damaged" when its
    /// grants do not verify; "Can't check now" when it holds no verified grant while an account's key cannot be read (its
    /// grants there are set aside, agent access 4.3); "No access" when no grant of it is in effect (access is off, or it
    /// holds none), so an app is never said to read what it cannot.
    static func status(of client: AccessClientRecord, grants: GrantSetReading) -> String {
        guard case .approved = client.decision else {
            return AgentsCopy.notAllowed
        }
        let set: VerifiedGrantSet
        switch grants {
        case .accessOff:
            return AgentsCopy.noAccess
        case .registryUnreadable, .anchorUnverified:
            return AgentsCopy.approvalDamaged
        case .verified(let verified):
            set = verified
        }
        let held = set.grants[client.identity.key] ?? []
        if !held.isEmpty {
            return held.contains { $0.body.scope == .readAndSend } ? AgentsCopy.canReadAndSend : AgentsCopy.canRead
        }
        if set.damaged.contains(where: { $0.client == client.identity.key }) {
            return AgentsCopy.approvalDamaged
        }
        return set.keyUnavailable.isEmpty ? AgentsCopy.noAccess : AgentsCopy.cantCheck
    }

    /// A client key in lowercase hexadecimal, the card's row identity.
    static func hex(_ key: ClientKey) -> String {
        key.bytes.map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }
}

/// The custodian's sealing keys, which answer agent access's MACs (agent access 4.3, 4.8), as the agent reads them.
nonisolated package struct CustodianAccessSealing: AccountSealingSource {
    /// The process's custodian.
    let custodian: KeyCustodian

    /// Sealing over `custodian`.
    package init(custodian: KeyCustodian) {
        self.custodian = custodian
    }

    /// The sealing key of `account` as the custodian knows it.
    package func sealing(for account: AccountKey) -> any SealingKeyProvider {
        custodian.sealingKey(for: account)
    }
}
