internal import FabricAccount
package import FabricCore
package import FabricMCP
package import FabricRuntime
internal import FabricStore

/// The user ID of each account a grant names (agent access 4.3): the registry's rows. The agent's composition backs it
/// with FabricAccount's registry (W12.7e); an account the registry no longer holds has none, and its grant is not in
/// effect.
package protocol GrantedAccountUsers: Sendable {
    /// The user of `account`, or `nil` when the registry holds no such account.
    func user(of account: AccountKey) async -> UserId?
}

/// Reading a connection's measurement in agent access's server (3.5, 5.9 step 2).
extension ClientMeasurement {
    /// The measured client a connection's principal carries (agent access 3.5); `nil` for an unidentifiable client or a
    /// principal that is no measurement. FabricPlatform's listener makes `ClientMeasurement` a `PeerPrincipal`, a
    /// conformance this module does not see, so the cast goes through `Any`.
    static func measured(_ principal: PeerMeasurement) -> MeasuredClient? {
        guard case .measured(let client)? = (principal.principal as Any) as? ClientMeasurement else {
            return nil
        }
        return client
    }
}

/// The production `GrantDirectory` (agent access 4.3, 5.9 step 2): the standing of a connection's measured client
/// read from the registry's anchored grants at each request, so a revocation or a narrowing reaches the next request.
///
/// An unmeasured connection is `unidentifiable`; a measured client the module does not name, or any client while agent
/// access is off, the registry cannot be read or the anchor does not authenticate the rows ("Approvals need review"),
/// is `notApproved`; a denied client is `denied`; an approved client gets one grant per account whose row verified, in
/// account order, with the interaction quirks of its measured code. An approved client with no grant in effect (every
/// account's key locked, every account gone) is `notApproved` as well, since nothing it calls can run.
package struct RegistryGrantDirectory: GrantDirectory {
    /// The verified grants.
    private let grants: AgentAccessGrants
    /// The accounts' user IDs.
    private let users: any GrantedAccountUsers
    /// Identities a test composition adds to the custom-scheme URL list (AA-P17); empty in production.
    private let extraURLIdentities: Set<String>
    /// Where each read of the grant set is counted (`accessWork`, 17.3).
    private let work: AccessWork

    /// A directory over `grants` and `users`, counting its grant-set reads in `work`.
    package init(grants: AgentAccessGrants, users: any GrantedAccountUsers, extraURLIdentities: Set<String> = [], work: AccessWork = AccessWork()) {
        self.grants = grants
        self.users = users
        self.extraURLIdentities = extraURLIdentities
        self.work = work
    }

    /// The standing of the client `principal` measures.
    package func standing(of principal: PeerMeasurement) async -> ClientStanding {
        guard let client = ClientMeasurement.measured(principal) else {
            return .unidentifiable
        }
        let key = client.key
        work.grantSetRead()
        guard case .verified(let set) = await grants.current(), let record = set.clients[key] else {
            return .notApproved(key)
        }
        switch record.decision {
        case .denied:
            return .denied(key)
        case .approved:
            var held: [AccessGrant] = []
            for grant in set.grants[key] ?? [] {
                guard let user = await users.user(of: grant.account) else {
                    continue
                }
                held.append(Self.grant(grant, user: user))
            }
            guard
                let approved = ApprovedClient(
                    key: key, grants: held, name: SheetText.name(record.identity.displayName),
                    elicitation: InteractionQuirks.rendersElicitation(client.code) ? .rendersWhatItDeclares : .ignoresElicitation,
                    stepURLs: InteractionQuirks.opensCustomSchemeURL(client.code, adding: extraURLIdentities) ? .opensCustomSchemes : .refusesCustomSchemes)
            else {
                return .notApproved(key)
            }
            return .approved(approved)
        }
    }

    /// The server's form of a verified grant, with every option a tool or the framework reads: the file step, the room
    /// filter, the first-contact and joining steps, and the channel pushes.
    package static func grant(_ grant: VerifiedGrant, user: UserId) -> AccessGrant {
        AccessGrant(
            client: grant.client, account: grant.account, user: user, scope: grant.body.scope, consentedClasses: grant.body.consentedClasses,
            generation: grant.generation, files: grant.body.options.files == .ask ? .askEachTime : .sendWithoutAsking,
            rooms: grant.body.options.encrypted == .included ? .everyRoom : .unencryptedOnly, newPeople: grant.body.options.newPeople,
            joining: grant.body.options.joining, pushes: grant.body.options.pushes)
    }
}
