package import FabricCore
package import FabricAccount
internal import FabricPlatform
package import FabricRuntime
package import FabricStore
package import FabricUI
internal import FabricWork
internal import Foundation
internal import os

/// Agent access as Settings › Agents reads and writes it (3.24.13): this Mac's preference, and the apps that use Fabric,
/// pending requests first.
@MainActor
package struct SettingsAgentParts {
    /// The preference now.
    package let access: () async -> AgentAccessState
    /// Keeps the preference; whether it was kept.
    package let keepAccess: (Bool) async -> Bool
    /// The apps for the signed-in accounts, each decided app's section naming the accounts by user ID.
    package let apps: ([RegisteredAccount]) async -> AgentAppsState
    /// The approval sheet of a request by its code, for the signed-in accounts (AA 4.5), or why none is offered.
    package let approval: (String, [RegisteredAccount]) async -> AgentApprovalReading
    /// The approval sheet of an approved app's new abilities, by the app's key (AA 4.2), or why none is offered.
    package let abilities: (String, [RegisteredAccount]) async -> AgentApprovalReading
    /// Allow on a sheet (a request's, or an app's new abilities'); what became of it.
    package let allow: (String, AgentApprovalChoice, [AccountKey]) async -> AgentAnswerOutcome
    /// Don't Allow on a request's sheet; what became of it.
    package let deny: (String, [AccountKey]) async -> AgentAnswerOutcome
    /// Whether an agent of this build has published its catalog, so a request can be reviewed (AA 4.3).
    package let agentStarted: () async -> Bool
    /// The Access pop-up of an approved app, by its key: whether its grants were rewritten at that scope.
    package let setScope: (String, AgentScope) async -> Bool
    /// The push options of an approved Claude Code app, by its key: whether its grants were rewritten so.
    package let setPushes: (String, AgentPushes) async -> Bool
    /// One ask option of an approved app, by its key: whether its grants were rewritten so.
    package let setAsk: (String, AgentAsk, Bool) async -> Bool
    /// The asks waiting for the person on the signed-in accounts (AA 4.7).
    package let steps: ([RegisteredAccount]) async -> [AgentPendingStep]
    /// Allow or Don't Allow on an ask, by its step id and account: whether the answer was recorded.
    package let answerStep: (String, AccountKey, Bool) async -> AgentAskAnswer
    /// Remove… on a decided app, by its key, for the signed-in accounts: whether its row and grants were deleted and the
    /// agent asked to delete its request.
    package let remove: (String, [AccountKey]) async -> Bool
    /// Forget All Apps… for the signed-in accounts: whether it was written.
    package let forgetAll: ([AccountKey]) async -> Bool
    /// Clear History… for the signed-in accounts: whether the agent was asked to delete the log as it stands.
    package let clearActivity: ([AccountKey]) async -> Bool
    /// One page of the activity log, newest first.
    package let activity: (AgentActivityRequest, [RegisteredAccount]) async -> AgentActivityPage?

    /// Parts of their closures.
    package init(
        access: @escaping () async -> AgentAccessState, keepAccess: @escaping (Bool) async -> Bool, apps: @escaping ([RegisteredAccount]) async -> AgentAppsState,
        approval: @escaping (String, [RegisteredAccount]) async -> AgentApprovalReading = { _, _ in .notWaiting },
        abilities: @escaping (String, [RegisteredAccount]) async -> AgentApprovalReading = { _, _ in .notWaiting },
        allow: @escaping (String, AgentApprovalChoice, [AccountKey]) async -> AgentAnswerOutcome = { _, _, _ in .failed },
        deny: @escaping (String, [AccountKey]) async -> AgentAnswerOutcome = { _, _ in .failed },
        agentStarted: @escaping () async -> Bool = { false }, setScope: @escaping (String, AgentScope) async -> Bool = { _, _ in false },
        setPushes: @escaping (String, AgentPushes) async -> Bool = { _, _ in false },
        setAsk: @escaping (String, AgentAsk, Bool) async -> Bool = { _, _, _ in false },
        steps: @escaping ([RegisteredAccount]) async -> [AgentPendingStep] = { _ in [] },
        answerStep: @escaping (String, AccountKey, Bool) async -> AgentAskAnswer = { _, _, _ in .failed },
        remove: @escaping (String, [AccountKey]) async -> Bool = { _, _ in false }, forgetAll: @escaping ([AccountKey]) async -> Bool = { _ in false },
        clearActivity: @escaping ([AccountKey]) async -> Bool = { _ in false },
        activity: @escaping (AgentActivityRequest, [RegisteredAccount]) async -> AgentActivityPage? = { _, _ in nil }
    ) {
        self.access = access
        self.keepAccess = keepAccess
        self.apps = apps
        self.approval = approval
        self.abilities = abilities
        self.allow = allow
        self.deny = deny
        self.agentStarted = agentStarted
        self.setScope = setScope
        self.setPushes = setPushes
        self.setAsk = setAsk
        self.steps = steps
        self.answerStep = answerStep
        self.remove = remove
        self.forgetAll = forgetAll
        self.clearActivity = clearActivity
        self.activity = activity
    }

    /// The parts over this Mac's preferences and the apps `reader` lists; without preferences (a process that opened none)
    /// the preference reads as unreadable and is never written.
    package static func over(
        _ preferences: DevicePreferences?, apps reader: AgentAppsReader?, approvals: AgentApprovals? = nil, activity log: AgentActivityReader? = nil
    ) -> SettingsAgentParts {
        SettingsAgentParts(
            access: {
                guard let preferences else {
                    return .unreadable
                }
                do {
                    return .known(try await preferences.agentAccess().serves)
                } catch {
                    Log.ui.error("agent access could not be read: \(cases: error)")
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
                    Log.ui.error("agent access could not be kept: \(cases: error)")
                    return false
                }
            },
            apps: { accounts in await reader?.apps(for: accounts.map(\.key), names: AgentAppsReader.names(of: accounts)) ?? .unreadable },
            approval: { code, accounts in await approvals?.approval(of: code, accounts: accounts) ?? .notWaiting },
            abilities: { client, accounts in await approvals?.abilities(of: client, accounts: accounts) ?? .notWaiting },
            allow: { code, choice, accounts in await approvals?.allow(code, choice, accounts: accounts) ?? .failed },
            deny: { code, accounts in await approvals?.deny(code, accounts: accounts) ?? .failed },
            agentStarted: { await approvals?.agentStarted() ?? false },
            setScope: { client, scope in await approvals?.setScope(of: client, to: scope) ?? false },
            setPushes: { client, pushes in await approvals?.setPushes(of: client, to: pushes) ?? false },
            setAsk: { client, kind, on in await approvals?.setAsk(of: client, kind: kind, to: on) ?? false },
            steps: { accounts in await approvals?.pendingSteps(accounts: accounts) ?? [] },
            answerStep: { step, account, allow in await approvals?.answerStep(step, account: account, allow: allow) ?? .failed },
            remove: { client, accounts in await approvals?.remove(client, accounts: accounts) ?? false },
            forgetAll: { accounts in await approvals?.forgetAll(accounts: accounts) ?? false },
            clearActivity: { accounts in await approvals?.clearActivity(accounts: accounts) ?? false },
            activity: { request, accounts in await log?.page(request, accounts: accounts) })
    }
}

/// What became of an answer on an approval sheet (agent access 4.4 step 5).
nonisolated package enum AgentAnswerOutcome: Sendable, Hashable {
    /// Written: the sheet closes.
    case kept
    /// The request was already answered (its client has a decision), so nothing was written: the sheet closes and the
    /// apps are read again, which show the first answer.
    case alreadyAnswered
    /// Not written: the sheet stays, saying so.
    case failed
}

/// What Review… finds for a request (agent access 4.3, 4.5): its sheet, or why none is offered.
nonisolated package enum AgentApprovalReading: Sendable, Hashable {
    /// The sheet, its sentences generated from the catalog the running agent published.
    case sheet(AgentApproval)
    /// No verified request has the code (it was answered, or it does not verify), or no approved app with that key has
    /// new abilities to review.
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

    /// The user IDs of `accounts` by key, which a decided app's section names its accounts by.
    package static func names(of accounts: [RegisteredAccount]) -> [AccountKey: String] {
        Dictionary(accounts.map { ($0.key, $0.userId.rawValue) }, uniquingKeysWith: { first, _ in first })
    }

    /// The apps for `accounts`, or unreadable when the requests or the module cannot be read; a decided app's section
    /// names its accounts by `names` and says when it last acted from the log, or that this could not be read.
    package func apps(for accounts: [AccountKey], names: [AccountKey: String] = [:]) async -> AgentAppsState {
        let requests: [StoredAccessRequest]
        let snapshot: AccessRegistrySnapshot
        let published: PublishedCatalogSummary
        do throws(StoreFailure) {
            requests = try await agentStore.accessRequests()
            snapshot = try await AgentAccessRegistry.open(paths, profile: .app).snapshot()
            published = try await agentStore.catalogSummary()
        } catch {
            Log.ui.error("the agent apps could not be read: \(cases: error)")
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
        let summary: CatalogSummary? =
            switch published {
            case .published(let summary): summary
            case .notPublished: nil
            }
        let lastUsed: [ClientKey: ServerInstant]?
        do throws(StoreFailure) {
            lastUsed = try await agentStore.lastActivity()
        } catch {
            Log.ui.error("the agent activity could not be read: \(cases: error)")
            lastUsed = nil
        }
        return .listed(Self.rows(listing, clients: snapshot.clients, grants: grants, catalog: summary, names: names, lastUsed: lastUsed))
    }

    /// The card's rows: verified requests, damaged requests, then the decided clients by name. A request row stays in
    /// `agent.sqlite` after its answer (only the agent writes that file), so a request is waiting only while its client
    /// has no decision: once Allow or Don't Allow is written, the client's own row says what it may do. An approved app
    /// whose grants have not consented to a class `catalog` (the running agent's) offers at their scope says "New abilities
    /// to review" and can be reviewed (4.2 "No silent widening").
    static func rows(
        _ listing: [AccessRequestListing], clients: [AccessClientRecord], grants: GrantSetReading, catalog: CatalogSummary? = nil,
        names: [AccountKey: String] = [:], lastUsed: [ClientKey: ServerInstant]? = [:]
    ) -> [AgentAppRow] {
        var rows: [AgentAppRow] = []
        let decided = Set(clients.map(\.identity.key))
        for entry in listing {
            if case .verified(let request) = entry, !decided.contains(request.identity.key) {
                rows.append(
                    AgentAppRow(
                        id: request.code.text, name: request.identity.displayName, status: AgentsCopy.waiting, request: request.code.text,
                        origin: Self.origin(of: request.identity, declared: request.declaredName)))
            }
        }
        for entry in listing {
            if case .damaged(let key) = entry, !decided.contains(key) {
                rows.append(AgentAppRow(id: Self.hex(key), name: AgentsCopy.damagedRequest, status: AgentsCopy.damagedRequestStatus))
            }
        }
        var declared: [ClientKey: String] = [:]
        for entry in listing {
            if case .verified(let request) = entry, let name = request.declaredName {
                declared[request.identity.key] = name
            }
        }
        for client in clients.sorted(by: { $0.identity.displayName < $1.identity.displayName }) {
            let detail = Self.detail(of: client, grants: grants, names: names, lastUsed: lastUsed.map { $0[client.identity.key] })
            let origin = Self.origin(of: client.identity, declared: declared[client.identity.key])
            if Self.hasNewAbilities(client, grants: grants, catalog: catalog) {
                rows.append(
                    AgentAppRow(
                        id: Self.hex(client.identity.key), name: client.identity.displayName, status: AgentsCopy.newAbilities, newAbilities: true, detail: detail,
                        origin: origin))
            } else {
                rows.append(
                    AgentAppRow(
                        id: Self.hex(client.identity.key), name: client.identity.displayName, status: Self.status(of: client, grants: grants), detail: detail,
                        origin: origin))
            }
        }
        return rows
    }

    /// What tells an unsigned app's row from another's (AA 16; every unsigned program is titled "An unsigned program"):
    /// the name it calls itself in its request, when it gave one, and its executable's path, home folder as `~`, cut in
    /// the middle when long; `nil` for signed and macOS code, whose name tells them apart.
    static func origin(of identity: ClientIdentity, declared: String?) -> String? {
        guard case .unstable(_, let path) = identity.code else {
            return nil
        }
        return AgentsCopy.origin(
            declared: declared.map(SheetText.name), path: SheetText.shortPath(path.rawValue, home: NSHomeDirectory()))
    }

    /// What a decided client's section shows (DESIGN.md 3.24.13): its measured signer; while it holds verified grants,
    /// their scope (Read and Send when one has it), the accounts they cover by user ID (in `names`, or "Removed account")
    /// and the earliest time one was granted, the ask options every grant turned off, and for Claude Code what its channel
    /// is pushed (AA 16: the push options only for a Claude Code identity; the most any of its grants pushes); and when it
    /// last acted.
    /// The section of `client`; `lastUsed` is nil when the activity log could not be read, and holds nil before its first
    /// action.
    static func detail(of client: AccessClientRecord, grants: GrantSetReading, names: [AccountKey: String], lastUsed: ServerInstant??) -> AgentAppDetail {
        var held: [VerifiedGrant] = []
        if case .approved = client.decision, case .verified(let set) = grants {
            held = set.grants[client.identity.key] ?? []
        }
        let scope: AgentScope? = held.isEmpty ? nil : held.contains { $0.body.scope == .readAndSend } ? .readAndSend : .readOnly
        let accounts = held.map { names[$0.account] ?? AgentActivityCopy.removedAccount }.sorted()
        let approved = held.compactMap(\.body.grantedAt).min()
        var pushes: AgentPushes?
        if !held.isEmpty, ClientHostKinds.isClaudeCode(client.identity.code) {
            let options = held.map(\.body.options.pushes)
            pushes = options.contains(.withNamesAndText) ? .withNamesAndText : options.contains(.referencesOnly) ? .referencesOnly : .off
        }
        // An ask shows ticked unless every grant turned it off, so the section never claims less asking than a grant does.
        let notAsked = held.isEmpty ? [] : held.map { AgentAsks.notAsked($0.body.options.asks) }.reduce(Set(AgentAsk.allCases)) { $0.intersection($1) }
        return AgentAppDetail(
            signer: signer(of: client.identity.code), scope: scope, accounts: accounts, approved: approved.map(Self.date),
            lastUsed: lastUsed.flatMap { $0 }.map(Self.date), pushes: pushes, notAsked: notAsked, lastUsedUnreadable: lastUsed == nil)
    }

    /// The signer line of `code`, each value from outside Fabric escaped and capped (`SheetText`).
    static func signer(of code: ClientCode) -> String {
        switch code {
        case .signed(let team, let identifier): AgentsCopy.signer(team: SheetText.name(team.rawValue), identifier: SheetText.name(identifier.rawValue))
        case .platform(let identifier): AgentsCopy.signer(macOS: SheetText.name(identifier.rawValue))
        case .unstable(_, let path): AgentsCopy.signer(unsigned: SheetText.path(path.rawValue))
        }
    }

    /// The instant on a homeserver's clock as a date to show.
    static func date(_ instant: ServerInstant) -> Date {
        Date(timeIntervalSince1970: TimeInterval(instant.milliseconds) / 1_000)
    }

    /// Whether an approved client holds a verified grant that has not consented to a class `catalog` offers at the
    /// grant's scope (4.2): those tools are withheld from it until the user reviews them.
    static func hasNewAbilities(_ client: AccessClientRecord, grants: GrantSetReading, catalog: CatalogSummary?) -> Bool {
        guard case .approved = client.decision, case .verified(let set) = grants, let catalog else {
            return false
        }
        return (set.grants[client.identity.key] ?? []).contains { grant in
            !catalog.offeredClasses(at: grant.body.scope).isSubset(of: grant.body.consentedClasses)
        }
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

/// The approval sheet's side in the app (agent access 4.4, 4.5, 4.2): reads a pending request, or an approved app's new
/// abilities, as its sheet draws it, and writes the person's answer through the app-only grant writer
/// (`AccessGrantWriter`, 4.3), which seals each grant under its account's key, anchors the set in the Keychain and posts
/// `agentAccessChanged`, so the agent reads the new grant at once. Only the app writes grants; the agent only reads them.
///
/// A request is found by its code among the requests verified under the accounts' keys, so a request row written or
/// changed outside Fabric is never offered or answered; a request whose client already has a decision is answered no
/// more (`AccessGrantWriter.answer`), so an Escape that lands after Allow never turns the approval into a refusal. Allow
/// is written only when the choice passes the sheet's own rule (`AgentApprovalChoice.canAllow`: an account, and "I
/// understand" for every kind but an application), whoever calls it. What the sheet says and what a grant consents to
/// come from the catalog summary the running agent published (`access_catalog`, 4.3): the sentence for each scope, the
/// file question, and the classes the catalog offers there, so a class a later release adds is not consented to until
/// the user reviews it (4.2 "No silent widening"), which `abilities(of:accounts:)` and Allow on its sheet do. With no
/// summary no approval is offered or written.
///
/// ```swift
/// guard case .sheet(let approval) = await approvals.approval(of: "K7Q-42F", accounts: listed) else { return }
/// let outcome = await approvals.allow("K7Q-42F", choice, accounts: keys)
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

    /// The sheet of the approved app whose key is `client` (lowercase hexadecimal, `AgentAppRow.id`) while it has new
    /// abilities to review (4.2): the classes the running agent's catalog offers now at its scope are more than its grants
    /// consented to. Its accounts are the signed-in ones among `accounts` it holds a verified grant on, and the sheet
    /// starts from its grants as they are; `notWaiting` when it has none to review, `agentNotStarted` with no catalog.
    package func abilities(of client: String, accounts: [RegisteredAccount]) async -> AgentApprovalReading {
        guard let summary = await summary() else {
            return .agentNotStarted
        }
        guard let held = await reviewable(client, summary: summary) else {
            return .notWaiting
        }
        let named = accounts.filter { account in held.grants.contains { $0.account == account.key } }
        let shown = named.map { AgentApprovalAccount(id: $0.key.rawValue, name: $0.userId.rawValue) }
        return .sheet(Self.review(of: held.record, grants: held.grants, accounts: shown, summary: summary))
    }

    /// Whether an agent of this build has published its catalog, so a request can be reviewed (4.3).
    package func agentStarted() async -> Bool {
        await summary() != nil
    }

    /// Allow (4.4 step 5) on the sheet with `code`: a pending request's code grants the accounts `choice` checks, at the
    /// scope it chose with its options, while its client has no decision; an approved app's key (a review of new
    /// abilities, 4.2) rewrites its grants the same way. The consented classes are the ones the published catalog
    /// offers at that scope, which the sheet's sentence named (4.2). Nothing is written without a published catalog, or
    /// when the choice fails the sheet's rule (`canAllow`).
    package func allow(_ code: String, _ choice: AgentApprovalChoice, accounts: [AccountKey]) async -> AgentAnswerOutcome {
        guard let summary = await summary() else {
            return .failed
        }
        if let request = await request(code, accounts: accounts) {
            let approval = Self.approval(of: request, accounts: [], summary: summary)
            guard choice.canAllow(approval) else {
                Log.ui.error("Allow without what the sheet requires was refused: \(choice.accounts.count, privacy: .public) accounts")
                return .failed
            }
            var grants: [AccountKey: GrantBody] = [:]
            for account in request.verifiedAccounts where choice.accounts.contains(account.rawValue) {
                grants[account] = grant(choice, on: account, summary: summary)
            }
            return await write { writer throws(GrantWriteFailure) in try await writer.answer(request, .allow(grants)) }
        }
        guard let held = await reviewable(code, summary: summary) else {
            return .failed
        }
        let approval = Self.review(of: held.record, grants: held.grants, accounts: [], summary: summary)
        guard choice.canAllow(approval) else {
            Log.ui.error("a review without what the sheet requires was refused")
            return .failed
        }
        var grants: [AccountKey: GrantBody] = [:]
        for grant in held.grants where choice.accounts.contains(grant.account.rawValue) {
            grants[grant.account] = self.grant(choice, on: grant.account, summary: summary)
        }
        return await write { writer throws(GrantWriteFailure) in try await writer.setGrants(of: held.record, grants: grants) }
    }

    /// Don't Allow (4.4) on the request with `code`, while its client has no decision; on a review of new abilities it
    /// writes nothing, so the app keeps its grants and the new tools stay withheld.
    package func deny(_ code: String, accounts: [AccountKey]) async -> AgentAnswerOutcome {
        guard let request = await request(code, accounts: accounts) else {
            return .failed
        }
        return await write { writer throws(GrantWriteFailure) in try await writer.answer(request, .deny) }
    }

    /// The Access pop-up of the approved app whose key is `client` (DESIGN.md 3.24.13, AA 4.6): every grant it holds is
    /// rewritten at `scope`, keeping its account, options and approval time as they are stored when the write is made,
    /// consenting to the classes the running agent's catalog offers at that scope, so the agent's next call honours it.
    /// Nothing is written without a published catalog or for an app that holds no verified grant. Each grant is changed
    /// in place (`AccessGrantWriter.editGrants`), so a change made just before is kept (audit T-28).
    package func setScope(of client: String, to scope: AgentScope) async -> Bool {
        guard let summary = await summary(), let held = await verifiedGrants(of: client), !held.grants.isEmpty else {
            return false
        }
        let access: AccessScope = scope == .readAndSend ? .readAndSend : .read
        let classes = summary.offeredClasses(at: access)
        return await write { writer throws(GrantWriteFailure) in
            try await writer.editGrants(of: held.record.identity.key) { grant in
                GrantBody(scope: access, options: grant.body.options, consentedClasses: classes, grantedAt: grant.body.grantedAt)
            }
        } == .kept
    }

    /// The push options of the approved Claude Code app whose key is `client` (AA 4.2, 8.7): every grant it holds is
    /// rewritten pushing as `pushes` says, keeping its scope, its other options, its consent and its approval time as they
    /// are stored when the write is made (`editGrants`, audit T-28), so the agent decides the next push from it, in a
    /// running session too. Nothing is written for an app that is not Claude
    /// Code (the pane offers it no push option) or holds no verified grant.
    package func setPushes(of client: String, to pushes: AgentPushes) async -> Bool {
        guard let held = await verifiedGrants(of: client), !held.grants.isEmpty, ClientHostKinds.isClaudeCode(held.record.identity.code) else {
            return false
        }
        let wanted: PushEvents =
            switch pushes {
            case .off: .off
            case .referencesOnly: .referencesOnly
            case .withNamesAndText: .withNamesAndText
            }
        return await write { writer throws(GrantWriteFailure) in
            try await writer.editGrants(of: held.record.identity.key) { grant in
                GrantBody(
                    scope: grant.body.scope, options: grant.body.options.with(pushes: wanted), consentedClasses: grant.body.consentedClasses,
                    grantedAt: grant.body.grantedAt)
            }
        } == .kept
    }

    /// One ask option of the approved app whose key is `client` (AA 4.2): every grant it holds is rewritten asking about
    /// `kind` first when `on`, not otherwise, keeping its scope, its other options, its consent and its approval time as
    /// they are stored when the write is made (`editGrants`, audit T-28), so the agent reads the next call under it. Nothing is written for an app that holds no verified grant.
    package func setAsk(of client: String, kind: AgentAsk, to on: Bool) async -> Bool {
        guard let held = await verifiedGrants(of: client), !held.grants.isEmpty else {
            return false
        }
        let ask = AgentAsks.kind(kind)
        return await write { writer throws(GrantWriteFailure) in
            try await writer.editGrants(of: held.record.identity.key) { grant in
                let options = grant.body.options
                return GrantBody(
                    scope: grant.body.scope, options: options.with(asks: options.asks.setting(ask, to: on ? .ask : .dontAsk)),
                    consentedClasses: grant.body.consentedClasses, grantedAt: grant.body.grantedAt)
            }
        } == .kept
    }

    /// Remove… (AA 4.6) on the decided app whose key is `client`: its row and grants are deleted, re-anchored and
    /// signalled, and the same write asks the agent, under a MAC of each of `accounts`, to delete the app's stored
    /// request, so the app leaves the pane and its next call is refused as a new request, as any unknown app's is.
    package func remove(_ client: String, accounts: [AccountKey]) async -> Bool {
        guard let record = await record(of: client), let file = await fileID() else {
            return false
        }
        return await write { writer throws(GrantWriteFailure) in
            try await writer.remove(record.identity.key, forgetting: file, accounts: accounts)
        } == .kept
    }

    /// Forget All Apps… (AA 4.6, 11): every client and grant row goes, and the agent is asked, under a MAC of each of
    /// `accounts`, to delete every request, step, operation, quota and activity row of its file.
    package func forgetAll(accounts: [AccountKey]) async -> Bool {
        guard let file = await fileID() else {
            return false
        }
        return await write { writer throws(GrantWriteFailure) in try await writer.forgetAll(of: file, accounts: accounts) } == .kept
    }

    /// Clear History… (AA 11): asks the agent, under a MAC of each of `accounts`, to delete every activity row of its
    /// file up to the newest one now.
    package func clearActivity(accounts: [AccountKey]) async -> Bool {
        guard let file = await fileID() else {
            return false
        }
        let newest: Int64
        do throws(StoreFailure) {
            newest = try await agentStore.activity(before: .max, client: nil, limit: 1).first?.seq ?? 0
        } catch {
            Log.ui.error("the agent activity could not be read: \(cases: error)")
            return false
        }
        return await write { writer throws(GrantWriteFailure) in try await writer.clearActivity(of: file, before: newest &+ 1, accounts: accounts) } == .kept
    }

    /// The identity of `agent.sqlite`, which a clear or a forget names so it never erases a later file (AA 11).
    private func fileID() async -> AgentFileID? {
        do throws(StoreFailure) {
            return try await agentStore.fileID()
        } catch {
            Log.ui.error("the agent file could not be read: \(cases: error)")
            return nil
        }
    }

    /// The decided client whose key is `client`, as the registry holds it.
    private func record(of client: String) async -> AccessClientRecord? {
        do throws(StoreFailure) {
            return try await AgentAccessRegistry.open(paths, profile: .app).snapshot().clients.first { AgentAppsReader.hex($0.identity.key) == client }
        } catch {
            Log.ui.error("the agent access module could not be read: \(cases: error)")
            return nil
        }
    }

    /// The approved client whose key is `client` with the grants of it that verify; `nil` when it is not approved or
    /// the grants do not verify.
    private func verifiedGrants(of client: String) async -> (record: AccessClientRecord, grants: [VerifiedGrant])? {
        let snapshot: AccessRegistrySnapshot
        do throws(StoreFailure) {
            snapshot = try await AgentAccessRegistry.open(paths, profile: .app).snapshot()
        } catch {
            Log.ui.error("the agent access module could not be read: \(cases: error)")
            return nil
        }
        guard let record = snapshot.clients.first(where: { AgentAppsReader.hex($0.identity.key) == client }), case .approved = record.decision else {
            return nil
        }
        let anchored: Result<GrantAnchorContents, GrantAnchorFailure>
        do throws(GrantAnchorFailure) {
            anchored = .success(try await anchor.contents())
        } catch {
            anchored = .failure(error)
        }
        guard case .verified(let set) = GrantVerifier.verify(snapshot, anchor: anchored, sealing: sealing) else {
            return nil
        }
        return (record, set.grants[record.identity.key] ?? [])
    }

    /// The grant `choice` makes on `account`: its scope, its options (the file question only where the catalog offers a
    /// tool that takes files at that scope, asked otherwise), the classes the catalog offers at that scope, and the time
    /// on the account's homeserver clock when known.
    private func grant(_ choice: AgentApprovalChoice, on account: AccountKey, summary: CatalogSummary) -> GrantBody {
        let scope: AccessScope = choice.readAndSend ? .readAndSend : .read
        let defaults = GrantOptions.defaults
        let files: AskFirst = summary.takesFiles(at: scope) == .takesFiles && !choice.askFiles ? .dontAsk : defaults.files
        // Read Only keeps every ask on: a later widening to Read and Send then starts from asking first.
        let asks = choice.readAndSend ? AskChoices(notAsked: Set(choice.notAsked.map(AgentAsks.kind))) : AskChoices.everything
        let options = GrantOptions(
            encrypted: choice.includeEncrypted ? .included : .excluded, asks: asks, files: files, sends: defaults.sends, pushes: defaults.pushes)
        let now: ServerInstant? =
            switch clocks.now(on: account) {
            case .known(let instant): instant
            default: nil
            }
        return GrantBody(scope: scope, options: options, consentedClasses: summary.offeredClasses(at: scope), grantedAt: now)
    }

    /// Runs `answer` on the grant writer: kept, already answered (the client has a decision), or failed (logged).
    func write(_ answer: (AccessGrantWriter) async throws(GrantWriteFailure) -> Void) async -> AgentAnswerOutcome {
        guard let writer = await writer() else {
            return .failed
        }
        do throws(GrantWriteFailure) {
            try await answer(writer)
            return .kept
        } catch .alreadyDecided {
            return .alreadyAnswered
        } catch {
            Log.ui.error("the answer could not be written: \(cases: error)")
            return .failed
        }
    }

    /// The verified request with `code` under the keys of `accounts`.
    private func request(_ code: String, accounts: [AccountKey]) async -> VerifiedAccessRequest? {
        let rows: [StoredAccessRequest]
        do throws(StoreFailure) {
            rows = try await agentStore.accessRequests()
        } catch {
            Log.ui.error("the agent requests could not be read: \(cases: error)")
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

    /// The approved client whose key is `client` with its verified grants, while a grant has not consented to a class
    /// `summary` offers at its scope; `nil` otherwise, or when the grants do not verify.
    private func reviewable(_ client: String, summary: CatalogSummary) async -> (record: AccessClientRecord, grants: [VerifiedGrant])? {
        let snapshot: AccessRegistrySnapshot
        do throws(StoreFailure) {
            snapshot = try await AgentAccessRegistry.open(paths, profile: .app).snapshot()
        } catch {
            Log.ui.error("the agent access module could not be read: \(cases: error)")
            return nil
        }
        guard let record = snapshot.clients.first(where: { AgentAppsReader.hex($0.identity.key) == client }) else {
            return nil
        }
        let anchored: Result<GrantAnchorContents, GrantAnchorFailure>
        do throws(GrantAnchorFailure) {
            anchored = .success(try await anchor.contents())
        } catch {
            anchored = .failure(error)
        }
        let grants = GrantVerifier.verify(snapshot, anchor: anchored, sealing: sealing)
        guard AgentAppsReader.hasNewAbilities(record, grants: grants, catalog: summary), case .verified(let set) = grants else {
            return nil
        }
        return (record, set.grants[record.identity.key] ?? [])
    }

    /// The catalog summary the running agent published at its start (4.3); `nil` when none is published or
    /// `agent.sqlite` cannot be read, so no approval is offered or written then.
    private func summary() async -> CatalogSummary? {
        let published: PublishedCatalogSummary
        do throws(StoreFailure) {
            published = try await agentStore.catalogSummary()
        } catch {
            Log.ui.error("the agent's catalog summary could not be read: \(cases: error)")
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
            Log.ui.error("the agent access module could not be opened: \(cases: error)")
            return nil
        }
    }

    /// The sheet's lines for `request` (4.5): the icon, title and signer chosen by the measured code only, the declared
    /// name when it differs, the kind's warning, each value from outside Fabric escaped and capped (`SheetText`), and the
    /// sentence and file question of each scope generated from what `summary` offers there (4.2).
    static func approval(of request: VerifiedAccessRequest, accounts: [AgentApprovalAccount], summary: CatalogSummary) -> AgentApproval {
        let sheet = Self.sheet(of: request.identity, teamName: request.teamName, declaredName: request.declaredName)
        return AgentApproval(
            code: request.code.text, subject: .request, icon: sheet.icon, title: sheet.title, lines: sheet.lines, warning: sheet.warning,
            needsAcknowledgement: sheet.needsAcknowledgement, accounts: accounts, readOnlySentence: summary.sentence(for: .read),
            readAndSendSentence: summary.sentence(for: .readAndSend), readOnlyTakesFiles: summary.takesFiles(at: .read) == .takesFiles,
            readAndSendTakesFiles: summary.takesFiles(at: .readAndSend) == .takesFiles)
    }

    /// The review sheet of an approved app's new abilities (4.2): the request sheet's icon, title, signer and warning
    /// for its identity, the sentences of what `summary` offers now, and its grants as they are as the starting choice
    /// (Read and Send when a grant has it, every account it holds checked, the options of its first grant), nothing
    /// acknowledged.
    static func review(of client: AccessClientRecord, grants: [VerifiedGrant], accounts: [AgentApprovalAccount], summary: CatalogSummary) -> AgentApproval {
        let sheet = Self.sheet(of: client.identity, teamName: nil, declaredName: nil)
        let options = grants.first?.body.options ?? .defaults
        let current = AgentApprovalChoice(
            readAndSend: grants.contains { $0.body.scope == .readAndSend }, accounts: Set(accounts.map(\.id)), includeEncrypted: options.encrypted == .included,
            notAsked: AgentAsks.notAsked(options.asks), understood: false, askFiles: options.files == .ask)
        return AgentApproval(
            code: AgentAppsReader.hex(client.identity.key), subject: .newAbilities, icon: sheet.icon, title: sheet.title, lines: sheet.lines,
            warning: sheet.warning, needsAcknowledgement: sheet.needsAcknowledgement, accounts: accounts, readOnlySentence: summary.sentence(for: .read),
            readAndSendSentence: summary.sentence(for: .readAndSend), readOnlyTakesFiles: summary.takesFiles(at: .read) == .takesFiles,
            readAndSendTakesFiles: summary.takesFiles(at: .readAndSend) == .takesFiles, reviewing: current)
    }

    /// The measured client's part of a sheet (4.5): its icon (the bundle's for signed and macOS code with a measured
    /// bundle, the generic executable icon otherwise and always for unsigned code), its title and signer chosen by the
    /// measured code only, the declared name when it differs, and the kind's warning with whether it needs "I
    /// understand".
    static func sheet(of identity: ClientIdentity, teamName: String?, declaredName: String?) -> MeasuredSheet {
        let name = SheetText.name(identity.displayName)
        var lines: [String] = []
        let title: String
        let icon: AgentAppIcon
        switch identity.code {
        case .signed(let team, let identifier):
            title = AgentsCopy.approvalTitle(name)
            icon = identity.iconPath.map(AgentAppIcon.bundle) ?? .genericExecutable
            let signer = teamName.map { "\(SheetText.name($0)) (\(team.rawValue))" } ?? team.rawValue
            lines.append("Signed by \(signer) \u{00B7} \(SheetText.name(identifier.rawValue))")
        case .platform(let identifier):
            title = AgentsCopy.approvalTitle(name)
            icon = identity.iconPath.map(AgentAppIcon.bundle) ?? .genericExecutable
            lines.append("Part of macOS \u{00B7} \(SheetText.name(identifier.rawValue))")
        case .unstable(_, let path):
            title = "Allow an unsigned program to use Fabric?"
            icon = .genericExecutable
            lines.append(SheetText.path(path.rawValue))
            lines.append("Unsigned program. Fabric asks again whenever it changes.")
        }
        if let declared = declaredName, declared != identity.displayName {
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
        return MeasuredSheet(icon: icon, title: title, lines: lines, warning: warning, needsAcknowledgement: unsigned || identity.kind != .application)
    }
}

/// The measured client's part of an approval sheet (agent access 4.5).
nonisolated struct MeasuredSheet: Sendable {
    /// The icon.
    let icon: AgentAppIcon
    /// The title.
    let title: String
    /// The secondary lines.
    let lines: [String]
    /// The kind's warning.
    let warning: String?
    /// Whether Allow waits for "I understand".
    let needsAcknowledgement: Bool
}

/// The pane's ask options and the grant's choices, one to one (AA 4.2).
nonisolated enum AgentAsks {
    /// The grant's kind of `ask`.
    static func kind(_ ask: AgentAsk) -> AskKind {
        switch ask {
        case .newPeople: .newPeople
        case .creating: .creating
        case .joining: .joining
        case .invitations: .invitations
        case .renaming: .renaming
        case .displayName: .displayName
        }
    }

    /// The pane's options `asks` turns off.
    static func notAsked(_ asks: AskChoices) -> Set<AgentAsk> {
        Set(AgentAsk.allCases.filter { asks.notAsked.contains(kind($0)) })
    }
}
