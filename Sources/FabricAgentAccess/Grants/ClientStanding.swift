package import FabricCore
package import FabricMCP
package import FabricRuntime
package import FabricStore
package import FabricWork

/// One grant as the server reads it (agent access 4.2, 4.3): a client on one account, with the scope, the classes the
/// user consented to and the generation every request checks. The stored, MAC-anchored form is the grant store's; the
/// server sees only grants that verified.
package struct AccessGrant: Sendable, Hashable {
    /// The measured client.
    package let client: ClientKey
    /// The account the grant covers.
    package let account: AccountKey
    /// The account's user ID, which names it to the client.
    package let user: UserId
    /// What the client may do there.
    package let scope: AccessScope
    /// The action classes the user saw described when granting this scope.
    package let consentedClasses: Set<ActionClass>
    /// Bumped by the app on every change.
    package let generation: Int64
    /// Whether a file from this Mac needs the user's Allow first ("Ask before sending files from this Mac", on by
    /// default, 4.2, 7.7). The refused locations hold either way.
    package let files: FileStepPolicy
    /// Which rooms the grant shows: "Include encrypted conversations" (on by default, 4.2, 4.10).
    package let rooms: GrantRoomFilter
    /// "Ask before messaging someone new" (off by default, 4.2): with `.ask`, a `message_person` that would create a chat
    /// waits for the user's Allow in the `first_contact` step, which shows the first message (15.8).
    package let newPeople: AskFirst
    /// "Ask before joining conversations" (off by default, 4.2): with `.ask`, a join of a conversation the user has not
    /// joined, the acceptance of an invitation among them, waits for the user's Allow in the `joining` step (15.10, 15.11).
    package let joining: AskFirst
    /// "Push events into Claude Code sessions" and "Include names and message text in pushes" (off by default, 4.2):
    /// whether a channel connection of the client is pushed this account's events, and with how much (8.7).
    package let pushes: PushEvents

    /// A grant; files ask first unless the user turned that off, every room shows unless the user left out encrypted
    /// conversations, messaging someone new and joining ask nothing unless the user turned them on, and nothing is
    /// pushed on a channel unless the user turned pushes on.
    package init(
        client: ClientKey, account: AccountKey, user: UserId, scope: AccessScope, consentedClasses: Set<ActionClass>, generation: Int64,
        files: FileStepPolicy = .askEachTime, rooms: GrantRoomFilter = .everyRoom, newPeople: AskFirst = .dontAsk, joining: AskFirst = .dontAsk,
        pushes: PushEvents = .off
    ) {
        self.pushes = pushes
        self.rooms = rooms
        self.newPeople = newPeople
        self.joining = joining
        self.client = client
        self.account = account
        self.user = user
        self.scope = scope
        self.consentedClasses = consentedClasses
        self.generation = generation
        self.files = files
    }

    /// Whether this grant lets a tool act in `actionClass` without a Fabric step: the scope admits the class and the
    /// user consented to it.
    package func admitsWithoutStep(_ actionClass: ActionClass) -> Bool {
        consentedClasses.contains(actionClass) && ScopeAdmission.admission(of: actionClass, at: scope) == .admitted
    }

    /// Whether this grant lets a tool act in `actionClass` at all (a step class counts).
    package func admits(_ actionClass: ActionClass) -> Bool {
        consentedClasses.contains(actionClass) && ScopeAdmission.admission(of: actionClass, at: scope) != .refused
    }
}

/// The grant option "Ask before sending files from this Mac" (agent access 4.2, 7.7).
package enum FileStepPolicy: Sendable, Hashable {
    /// Every file read from this Mac asks first in Fabric's step sheet (the default).
    case askEachTime
    /// Ordinary paths are read at once; the refused locations still hold.
    case sendWithoutAsking
}

/// An approved client with every grant it holds, in account order (agent access 4.3).
package struct ApprovedClient: Sendable, Hashable {
    /// The client.
    package let key: ClientKey
    /// Its grants, one per account, never empty.
    package let grants: [AccessGrant]
    /// Its measured display name, escaped and capped (`SheetText.name`), as the notices of its steps and operations
    /// name it (4.7); never the name it declares.
    package let name: String
    /// Whether the measured client renders the elicitation it declares (`InteractionQuirks`, 7.4), which picks the
    /// interaction route and grants nothing.
    package let elicitation: ElicitationRendering
    /// Whether the measured client opens a custom-scheme URL elicitation (`InteractionQuirks`, AA-P17), which alone
    /// allows a step's URL route (4.7) and grants nothing.
    package let stepURLs: StepURLRendering

    /// A client with `grants`; `nil` when there are none, since a client with no grant is not approved. The grant
    /// directory reads `elicitation` from `InteractionQuirks.rendersElicitation(_:)` and `stepURLs` from
    /// `InteractionQuirks.opensCustomSchemeURL(_:adding:)` over the measured client; a client not so recorded gets no URL.
    package init?(
        key: ClientKey, grants: [AccessGrant], name: String, elicitation: ElicitationRendering = .rendersWhatItDeclares,
        stepURLs: StepURLRendering = .refusesCustomSchemes
    ) {
        guard !grants.isEmpty, grants.allSatisfy({ $0.client == key }) else {
            return nil
        }
        self.key = key
        self.grants = grants
        self.name = name
        self.elicitation = elicitation
        self.stepURLs = stepURLs
    }
}

/// Whether a measured client may be sent a step's `x-fabric-open:` URL elicitation (agent access 4.7, AA-P17). The URL
/// has no host, which a conforming client may refuse, so only a client the probe recorded gets it.
package enum StepURLRendering: Sendable, Hashable {
    /// `InteractionQuirks` records the client as showing and opening custom-scheme URLs.
    case opensCustomSchemes
    /// Every other client: the complete waiting result, the step notice and "Needs you".
    case refusesCustomSchemes
}

/// Whether a measured client renders the elicitation it declares (agent access 7.4).
package enum ElicitationRendering: Sendable, Hashable {
    /// It renders what it declares.
    case rendersWhatItDeclares
    /// It declares elicitation without rendering it (Claude Desktop and Cowork today): it gets the token fallback.
    case ignoresElicitation
}

/// Where a connection's client stands, decided from the measured principal at each use, so a revocation reaches the
/// next request (agent access 3.6, 4.3).
package enum ClientStanding: Sendable, Hashable {
    /// The client could not be measured.
    case unidentifiable
    /// Measured, with no grant and no denial.
    case notApproved(ClientKey)
    /// The user denied it.
    case denied(ClientKey)
    /// Approved, with its grants.
    case approved(ApprovedClient)
}

/// The grants the server reads (agent access 4.3): the agent's reader of the anchored grant set. A protocol so the
/// framework tests and the fixture host supply grants without the Keychain, and so nothing in the agent can write one.
package protocol GrantDirectory: Sendable {
    /// The standing of the client `principal` measures.
    func standing(of principal: PeerMeasurement) async -> ClientStanding
}
