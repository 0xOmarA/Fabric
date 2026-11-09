package import FabricCore
package import FabricAccount
internal import FabricPlatform
package import FabricRuntime
package import FabricStore
package import FabricUI
internal import FabricWork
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
    /// The approval sheet of a request by its code, for the signed-in accounts (AA 4.5), or why none is offered.
    package let approval: (String, [RegisteredAccount]) async -> AgentApprovalReading
    /// Allow on a request's sheet; whether the grants were kept.
    package let allow: (String, AgentApprovalChoice, [AccountKey]) async -> Bool
    /// Don't Allow on a request's sheet; whether the refusal was kept.
    package let deny: (String, [AccountKey]) async -> Bool

    /// Parts of their closures.
    package init(
        access: @escaping () async -> AgentAccessState, keepAccess: @escaping (Bool) async -> Bool, apps: @escaping ([AccountKey]) async -> AgentAppsState,
        approval: @escaping (String, [RegisteredAccount]) async -> AgentApprovalReading = { _, _ in .notWaiting },
        allow: @escaping (String, AgentApprovalChoice, [AccountKey]) async -> Bool = { _, _, _ in false },
        deny: @escaping (String, [AccountKey]) async -> Bool = { _, _ in false }
    ) {
        self.access = access
        self.keepAccess = keepAccess
        self.apps = apps
        self.approval = approval
        self.allow = allow
        self.deny = deny
    }

    /// The parts over this Mac's preferences and the apps `reader` lists; without preferences (a process that opened none)
    /// the preference reads as unreadable and is never written.
    package static func over(_ preferences: DevicePreferences?, apps reader: AgentAppsReader?, approvals: AgentApprovals? = nil) -> SettingsAgentParts {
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
            apps: { accounts in await reader?.apps(for: accounts) ?? .unreadable },
            approval: { code, accounts in await approvals?.approval(of: code, accounts: accounts) ?? .notWaiting },
            allow: { code, choice, accounts in await approvals?.allow(code, choice, accounts: accounts) ?? false },
            deny: { code, accounts in await approvals?.deny(code, accounts: accounts) ?? false })
    }
}

/// What Review… finds for a request (agent access 4.3, 4.5): its sheet, or why none is offered.
nonisolated package enum AgentApprovalReading: Sendable, Hashable {
    /// The sheet, its sentences generated from the catalog the running agent published.
    case sheet(AgentApproval)
    /// No verified request has the code: it was answered, or it does not verify.
    case notWaiting
    /// The request waits, but no agent of this build has published its catalog, so Fabric cannot say what the app
    /// would be allowed to do: no approval is offered, and the pane says "Fabric's agent hasn't started yet."
    case agentNotStarted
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

    /// The card's rows: verified requests, damaged requests, then the decided clients by name. A request row stays in
    /// `agent.sqlite` after its answer (only the agent writes that file), so a request is waiting only while its client
    /// has no decision: once Allow or Don't Allow is written, the client's own row says what it may do.
    static func rows(_ listing: [AccessRequestListing], clients: [AccessClientRecord], grants: GrantSetReading) -> [AgentAppRow] {
        var rows: [AgentAppRow] = []
        let decided = Set(clients.map(\.identity.key))
        for entry in listing {
            if case .verified(let request) = entry, !decided.contains(request.identity.key) {
                rows.append(AgentAppRow(id: request.code.text, name: request.identity.displayName, status: AgentsCopy.waiting, request: request.code.text))
            }
        }
        for entry in listing {
            if case .damaged(let key) = entry, !decided.contains(key) {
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

/// The approval sheet's side in the app (agent access 4.4, 4.5): reads a pending request as its sheet draws it, and
/// writes the person's answer through the app-only grant writer (`AccessGrantWriter`, 4.3), which seals each grant under
/// its account's key, anchors the set in the Keychain and posts `agentAccessChanged`, so the agent reads the new grant
/// at once. Only the app writes grants; the agent only reads them.
///
/// A request is found by its code among the requests verified under the accounts' keys, so a request row written or
/// changed outside Fabric is never offered or answered. What the sheet says and what a grant consents to come from the
/// catalog summary the running agent published (`access_catalog`, 4.3): the sentence for each scope, and the classes
/// the catalog offers there, so a class a later release adds is not consented to until the user reviews it (4.2 "No
/// silent widening"). With no summary no approval is offered or written.
///
/// ```swift
/// guard case .sheet(let approval) = await approvals.approval(of: "K7Q-42F", accounts: listed) else { return }
/// let kept = await approvals.allow("K7Q-42F", choice, accounts: keys)
/// ```
nonisolated package struct AgentApprovals: Sendable {
    /// `agent.sqlite`, which holds the requests the agent recorded.
    let agentStore: AgentStatusStore
    /// The data root, whose registry holds agent access's module.
    let paths: FabricPaths
    /// The Keychain anchor of the grant set, which the writer updates.
    let anchor: any GrantAnchorWriting
    /// The accounts' sealing keys.
    let sealing: any AccountSealingSource
    /// The process signals the writer posts `agentAccessChanged` on.
    let signals: any ProcessSignals
    /// The homeserver clocks a grant's time is read from.
    let clocks: HomeserverClockBook

    /// The approvals over the app's stores, Keychain, keys, signals and server clocks.
    package init(
        agentStore: AgentStatusStore, paths: FabricPaths, anchor: any GrantAnchorWriting, sealing: any AccountSealingSource, signals: any ProcessSignals,
        clocks: HomeserverClockBook
    ) {
        self.agentStore = agentStore
        self.paths = paths
        self.anchor = anchor
        self.sealing = sealing
        self.signals = signals
        self.clocks = clocks
    }

    /// The sheet of the request with `code`, verified under the keys of `accounts` (the signed-in accounts, which name
    /// its checkboxes), with the sentences of the catalog the running agent published; `notWaiting` when no verified
    /// request has that code (it was answered, or it does not verify), `agentNotStarted` when no catalog is published.
    package func approval(of code: String, accounts: [RegisteredAccount]) async -> AgentApprovalReading {
        guard let request = await request(code, accounts: accounts.map(\.key)) else {
            return .notWaiting
        }
        guard let summary = await summary() else {
            return .agentNotStarted
        }
        let named = accounts.filter { request.verifiedAccounts.contains($0.key) }
        return .sheet(
            Self.approval(of: request, accounts: named.map { AgentApprovalAccount(id: $0.key.rawValue, name: $0.userId.rawValue) }, summary: summary))
    }

    /// Allow (4.4 step 5): grants the accounts `choice` checks of the request with `code`, at the scope it chose with its
    /// options; the consented classes are the ones the published catalog offers at that scope, which the sheet's
    /// sentence named (4.2). Nothing is written without a published catalog. Whether it was kept.
    package func allow(_ code: String, _ choice: AgentApprovalChoice, accounts: [AccountKey]) async -> Bool {
        guard let request = await request(code, accounts: accounts), let summary = await summary() else {
            return false
        }
        let scope: AccessScope = choice.readAndSend ? .readAndSend : .read
        let defaults = GrantOptions.defaults
        let options = GrantOptions(
            encrypted: choice.includeEncrypted ? .included : .excluded, newPeople: choice.readAndSend && choice.askNewPeople ? .ask : .dontAsk,
            joining: choice.readAndSend && choice.askJoining ? .ask : .dontAsk, files: defaults.files, sends: defaults.sends, pushes: defaults.pushes)
        let consented = summary.offeredClasses(at: scope)
        var grants: [AccountKey: GrantBody] = [:]
        for account in request.verifiedAccounts where choice.accounts.contains(account.rawValue) {
            let now: ServerInstant? =
                switch clocks.now(on: account) {
                case .known(let instant): instant
                default: nil
                }
            grants[account] = GrantBody(scope: scope, options: options, consentedClasses: consented, grantedAt: now)
        }
        guard let writer = await writer() else {
            return false
        }
        do {
            try await writer.approve(request, grants: grants)
            return true
        } catch {
            Log.ui.error("the approval could not be written: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Don't Allow (4.4) on the request with `code`. Whether it was kept.
    package func deny(_ code: String, accounts: [AccountKey]) async -> Bool {
        guard let request = await request(code, accounts: accounts), let writer = await writer() else {
            return false
        }
        do {
            try await writer.deny(request)
            return true
        } catch {
            Log.ui.error("the refusal could not be written: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The verified request with `code` under the keys of `accounts`.
    private func request(_ code: String, accounts: [AccountKey]) async -> VerifiedAccessRequest? {
        let rows: [StoredAccessRequest]
        do throws(StoreFailure) {
            rows = try await agentStore.accessRequests()
        } catch {
            Log.ui.error("the agent requests could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
        let keyrings = accounts.map { AccessKeyring(account: $0, source: sealing) }
        for entry in AccessRequestReader.listing(of: rows, accounts: keyrings) {
            if case .verified(let request) = entry, request.code.text == code {
                return request
            }
        }
        return nil
    }

    /// The catalog summary the running agent published at its start (4.3); `nil` when none is published or
    /// `agent.sqlite` cannot be read, so no approval is offered or written then.
    private func summary() async -> CatalogSummary? {
        let published: PublishedCatalogSummary
        do throws(StoreFailure) {
            published = try await agentStore.catalogSummary()
        } catch {
            Log.ui.error("the agent's catalog summary could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard case .published(let summary) = published else {
            return nil
        }
        return summary
    }

    /// The grant writer over the registry's module.
    private func writer() async -> AccessGrantWriter? {
        do {
            let registry = try await AgentAccessRegistry.open(paths, profile: .app)
            return AccessGrantWriter(registry: registry, anchor: anchor, sealing: sealing, signals: signals)
        } catch {
            Log.ui.error("the agent access module could not be opened: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The sheet's lines for `request` (4.5): the title and signer chosen by the measured code only, the declared name
    /// when it differs, the kind's warning, each value from outside Fabric escaped and capped (`SheetText`), and the
    /// sentence of each scope generated from the classes `summary` offers there (4.2).
    static func approval(of request: VerifiedAccessRequest, accounts: [AgentApprovalAccount], summary: CatalogSummary) -> AgentApproval {
        let identity = request.identity
        let name = SheetText.name(identity.displayName)
        var lines: [String] = []
        let title: String
        switch identity.code {
        case .signed(let team, let identifier):
            title = AgentsCopy.approvalTitle(name)
            let signer = request.teamName.map { "\(SheetText.name($0)) (\(team.rawValue))" } ?? team.rawValue
            lines.append("Signed by \(signer) \u{00B7} \(SheetText.name(identifier.rawValue))")
        case .platform(let identifier):
            title = AgentsCopy.approvalTitle(name)
            lines.append("Part of macOS \u{00B7} \(SheetText.name(identifier.rawValue))")
        case .unstable(_, let path):
            title = "Allow an unsigned program to use Fabric?"
            lines.append(SheetText.path(path.rawValue))
            lines.append("Unsigned program. Fabric asks again whenever it changes.")
        }
        if let declared = request.declaredName, declared != identity.displayName {
            lines.append("Calls itself \u{201C}\(SheetText.name(declared))\u{201D}.")
        }
        let unsigned: Bool
        if case .unstable = identity.code {
            unsigned = true
        } else {
            unsigned = false
        }
        let warning: String?
        switch identity.kind {
        case .application:
            warning = unsigned ? "Fabric can't tell who made this program." : nil
            if !unsigned {
                lines.append("Other programs on this Mac that start \u{201C}\(name)\u{201D} in the background get this access too.")
            }
        case .commandLineAgent:
            warning = "Any program on this Mac that can run \(name) gets this access, including scripts and other apps that start it without you."
        case .terminal:
            warning = "Allowing \(name) lets every program you run in \(name) use Fabric with this access."
        case .interpreter:
            warning = "Allowing \(name) lets every script it runs use Fabric with this access."
        case .extensionHost:
            warning = "Allowing \(name) lets every extension it runs use Fabric with this access."
        case .remoteSession:
            warning = "Allowing remote sessions lets every program run over SSH as you use Fabric with this access."
        case .program:
            warning = unsigned ? "Fabric can't tell who made this program." : "Any program on this Mac that can run \u{201C}\(name)\u{201D} gets this access."
        }
        return AgentApproval(
            code: request.code.text, title: title, lines: lines, warning: warning, needsAcknowledgement: unsigned || identity.kind != .application,
            accounts: accounts, readOnlySentence: summary.sentence(for: .read), readAndSendSentence: summary.sentence(for: .readAndSend))
    }
}
