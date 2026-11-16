import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricWork

/// What AA-T16 `kitCoversEveryGateCaseEventKindAndLeaf` checks (agent access 17.5; W12.7i), as functions of plain values
/// so the test runs them over the kit's real tables and over tables with one hole each: every gate case a declaring
/// fixture and every declared gate a witness that makes its fact hold; every `AccountAction` a classification a
/// falsifier really reaches; every event kind a trigger and every journal source a kind; every required member's leaf a
/// synthesis rule; and every needs-user reason a destination and an answer the host's `answerNeedsUser` can carry out,
/// over a sample of every `ParkReason` case that an exhaustive switch keeps complete (`ParkCase`) and every reason a
/// registered kind declares its own readings return (`RegisteredCommandPayload.needsUserReasons`, the only ones the
/// reader passes on). The leak-probe leg (every `AgentReadable` type has a probe in the generated index) is W12.8's.
enum KitCoverage {
    /// The gaps the kit knows it has today, each closed by the package named, so AA-T16 fails on any other: the
    /// `messages_missing` trigger (the proxy cutting a sync short in the muted room, 17.6, not built yet; W12.8's AA-S10
    /// and `mutedRoomGapReturnsMessagesMissingThenTheMessages` need it), and the to-device and account-data sources,
    /// which W12.7m's `fixture_device_ping` and `fixture_account_data` kinds use (with their triggers) when they land.
    static let owed: Set<KitGap> = [.kindWithoutTrigger("messages_missing"), .sourceWithoutKind(.toDevice), .sourceWithoutKind(.accountData)]

    /// The gate cases no fixture declares: each case needs a fixture that runs it before a real tool does (7.9).
    static func gateCasesWithoutAFixture(declaredByFixtures: Set<GateCase>) -> [KitGap] {
        GateCase.allCases.filter { !declaredByFixtures.contains($0) }.map(KitGap.gateCaseWithoutFixture)
    }

    /// The gates of `tool` with no witness that makes their fact hold: a membership no witness knows (`witnesses`
    /// throws), or a membership set no reachable membership is in.
    static func gatesWithoutAWitness(of tool: String, _ witnesses: () throws -> [GateWitness]) -> [KitGap] {
        let found: [GateWitness]
        do {
            found = try witnesses()
        } catch {
            return [.gateWithoutWitness(tool: tool, gate: "\(error)")]
        }
        return found.filter { witness in
            switch witness {
            case .membership: witness.membership(holds: true) == nil
            case .action, .pendingInvite, .sendEvent, .sendState, .power: false
            }
        }.map { KitGap.gateWithoutWitness(tool: tool, gate: $0.description) }
    }

    /// The `AccountAction`s whose classification under `classify` no falsifier reaches, read from production's own
    /// capabilities: `.universal` only for an action a guest on the spec's minimum version has and no server rewrite
    /// withholds; `.guestAccount` only for one a guest lacks on the newest version; `.guestOnSpecMinimum` only for one a
    /// guest lacks on the minimum; `.serverRewrite` only for one a full account loses when the server withholds every
    /// account fact it can (`ServerRewrite.policy`). The classification itself is an exhaustive switch, so an action
    /// without one does not compile; this leg catches one that names a false side the witness cannot make.
    static func misclassifiedActions(_ classify: (AccountAction) -> AccountActionWitness) throws -> [KitGap] {
        let newest = AccountCapabilities(access: .guest, versions: .known(ServerRewrite.newest))
        let minimum = AccountCapabilities(access: .guest, versions: .known(ServerRewrite.minimum))
        let rewritten = AccountCapabilities(access: .member, versions: .known(ServerRewrite.newest), policy: try ServerRewrite.policy())
        return AccountAction.allCases.compactMap { action in
            let witness = classify(action)
            let reached =
                switch witness {
                case .universal: minimum.availability(of: action) == .offered && rewritten.availability(of: action) == .offered
                case .variesByAccount(falseBy: .guestAccount): newest.availability(of: action) != .offered
                case .variesByAccount(falseBy: .guestOnSpecMinimum): minimum.availability(of: action) != .offered
                case .variesByAccount(falseBy: .serverRewrite): rewritten.availability(of: action) != .offered
                }
            return reached ? nil : .actionMisclassified("\(action) as \(witness)")
        }
    }

    /// The event kinds of `kinds` with no trigger among `triggers` (17.6: one `EventTrigger` per kind).
    static func kindsWithoutATrigger(_ kinds: [String], triggers: Set<String>) -> [KitGap] {
        kinds.filter { !triggers.contains($0) }.map(KitGap.kindWithoutTrigger)
    }

    /// The arrival journal's sources no kind's filter reads (8.4): a source the journal records that no kind turns into
    /// an event is work for nothing, or a kind someone forgot.
    static func sourcesWithoutAKind(_ kinds: [Set<ArrivalSource>]) -> [KitGap] {
        let read = kinds.reduce(into: Set<ArrivalSource>()) { $0.formUnion($1) }
        return ArrivalSource.allCases.filter { !read.contains($0) }.map(KitGap.sourceWithoutKind)
    }

    /// The required members of `tool`'s input schema whose leaf has no `ArgumentSynthesis` rule, so a case that does not
    /// register them could not run.
    static func leavesWithoutARule(of tool: String, inputSchema: JSONView) -> [KitGap] {
        let required = (try? inputSchema.decode([String].self, at: "required")) ?? []
        return required.compactMap { member in
            guard let leaf = try? inputSchema.member("properties").member(JSONKey(member)), ArgumentSynthesis.rule(for: leaf) != nil else {
                return .leafWithoutRule(tool: tool, member: member)
            }
            return nil
        }
    }

    /// The needs-user reasons of `statuses` with no destination the test host resolves or no answer the host's
    /// `answerNeedsUser` carries out (4.7): a park's destination names the intent it parked, and any record destination
    /// resolves to its name and reference (whether the app has a sheet for that name is the app's
    /// `everyRecordDestinationOpensASheet`, not this check); a park sheet's answer is the password
    /// (`interactiveAuthRequired`) or a retry or cancel of a park that waits for the user, and a command answer names a
    /// kind of `kinds`.
    static func reasonsWithoutARoute(_ statuses: [(intent: CommandID, status: KindStatus)], kinds: Set<CommandKindID>) -> [KitGap] {
        statuses.flatMap { parked -> [KitGap] in
            guard case .needsUser(let reason) = parked.status else {
                return []
            }
            var gaps: [KitGap] = []
            switch reason.destination {
            case .parkedIntent(let intent) where intent == parked.intent: break
            case .record: break
            case .parkedIntent: gaps.append(.reasonWithoutDestination(reason.wait.rawValue + ": " + reason.sentence))
            }
            switch reason.answer {
            case .parkSheet(let park) where park.waitsForUser: break
            case .command(let kind) where kinds.contains(kind): break
            case .parkSheet, .command: gaps.append(.reasonWithoutAnswer(reason.wait.rawValue + ": " + reason.sentence))
            }
            return gaps
        }
    }

    /// The needs-user statuses the kinds of `declared` declare their own readings return: a park's, every sampled park
    /// reason as `KindStatus.parked` gives it (`parkedStatuses`); a kind's own park's, its reason at the sample intent it
    /// parks; and a record's, its reason for a sample record.
    static func declaredStatuses(_ declared: [CommandKindID: [RegisteredNeedsUser]]) throws -> [(intent: CommandID, status: KindStatus)] {
        try declared.values.flatMap { reasons in
            try reasons.flatMap { reason -> [(intent: CommandID, status: KindStatus)] in
                switch reason {
                case .park:
                    try parkedStatuses()
                case .ownPark(let own):
                    [Self.parkedOnItsOwnIntent(own)]
                case .record(let record):
                    [(CommandID.random(), .needsUser(record.reason(for: RecordReference("kit-coverage"))))]
                }
            }
        }
    }

    /// A kind's own park's status, at a sample intent of its own.
    private static func parkedOnItsOwnIntent(_ own: OwnParkNeedsUser) -> (intent: CommandID, status: KindStatus) {
        let intent = CommandID.random()
        return (intent, .needsUser(own.reason(opening: intent)))
    }

    /// Every sampled park reason, each parked on its own intent: what `KindStatus.parked(_:opening:)` turns into a status,
    /// the needs-user reasons among them.
    static func parkedStatuses() throws -> [(intent: CommandID, status: KindStatus)] {
        try parkReasons().map { reason in
            let intent = CommandID.random()
            return (intent, KindStatus.parked(reason, opening: intent))
        }
    }

    /// A sample of every `ParkReason` case, read from `ParkCase.allCases`: `ParkCase` reads its case from a reason by an
    /// exhaustive switch, so a new park reason does not compile here until it has a case and a sample, and its status
    /// then enters the needs-user leg's table. A document that needs attention is sampled once per `SharedDocumentKey`
    /// case the same way (`DocumentCase`).
    static func parkReasons() throws -> [ParkReason] {
        try ParkCase.allCases.flatMap { try $0.samples() }
    }
}

/// A `ParkReason` case without its values (AA-T16). Read from a reason by an exhaustive switch, so a new park reason does
/// not compile here until it has its case, whose `samples` put its status in the needs-user leg's table.
enum ParkCase: String, Sendable, Hashable, CaseIterable {
    /// `ParkReason.interactiveAuthRequired`.
    case interactiveAuthRequired
    /// `ParkReason.blockedByPolicy`.
    case blockedByPolicy
    /// `ParkReason.signedOut`.
    case signedOut
    /// `ParkReason.accountRestricted`.
    case accountRestricted
    /// `ParkReason.dependencyFailed`.
    case dependencyFailed
    /// `ParkReason.storageUnavailable`.
    case storageUnavailable
    /// `ParkReason.documentNeedsAttention`.
    case documentNeedsAttention
    /// `ParkReason.noConnection`.
    case noConnection

    /// The case of `reason`.
    init(_ reason: ParkReason) {
        switch reason {
        case .interactiveAuthRequired: self = .interactiveAuthRequired
        case .blockedByPolicy: self = .blockedByPolicy
        case .signedOut: self = .signedOut
        case .accountRestricted: self = .accountRestricted
        case .dependencyFailed: self = .dependencyFailed
        case .storageUnavailable: self = .storageUnavailable
        case .documentNeedsAttention: self = .documentNeedsAttention
        case .noConnection: self = .noConnection
        }
    }

    /// Reasons of this case, one for each value `KindStatus.parked` could tell apart: a document that needs attention
    /// once per kind of document.
    func samples() throws -> [ParkReason] {
        switch self {
        case .interactiveAuthRequired: [.interactiveAuthRequired]
        case .blockedByPolicy: [.blockedByPolicy]
        case .signedOut: [.signedOut]
        case .accountRestricted: [.accountRestricted]
        case .dependencyFailed: [.dependencyFailed(IntentID.random())]
        case .storageUnavailable: [.storageUnavailable]
        case .documentNeedsAttention: try DocumentCase.allCases.map { .documentNeedsAttention(try $0.sample()) }
        case .noConnection: [.noConnection]
        }
    }
}

/// A `SharedDocumentKey` case without its values (AA-T16), read from a key by an exhaustive switch like `ParkCase`, so a
/// document that needs attention is parked once per kind of document.
enum DocumentCase: String, Sendable, Hashable, CaseIterable {
    /// `SharedDocumentKey.globalAccountData`.
    case globalAccountData
    /// `SharedDocumentKey.roomAccountData`.
    case roomAccountData
    /// `SharedDocumentKey.state`.
    case state
    /// `SharedDocumentKey.pushRule`.
    case pushRule
    /// `SharedDocumentKey.roomTags`.
    case roomTags

    /// The case of `key`.
    init(_ key: SharedDocumentKey) {
        switch key {
        case .globalAccountData: self = .globalAccountData
        case .roomAccountData: self = .roomAccountData
        case .state: self = .state
        case .pushRule: self = .pushRule
        case .roomTags: self = .roomTags
        }
    }

    /// A key of this case.
    func sample() throws -> SharedDocumentKey {
        let room = try RoomId("!kit-coverage:fabric.test")
        let type = try EventType("m.kit_coverage")
        return switch self {
        case .globalAccountData: .globalAccountData(type)
        case .roomAccountData: .roomAccountData(room, type)
        case .state: .state(room, type, StateKey(""))
        case .pushRule: .pushRule(.override, SharedDocumentKey.RuleID("kit-coverage"))
        case .roomTags: .roomTags(room)
        }
    }
}

/// One thing the kit does not cover (AA-T16).
enum KitGap: Sendable, Hashable, CustomStringConvertible {
    /// No fixture declares a gate of this case.
    case gateCaseWithoutFixture(GateCase)
    /// A tool declares a gate whose fact no witness can make hold.
    case gateWithoutWitness(tool: String, gate: String)
    /// An `AccountAction`'s classification names a side no falsifier reaches.
    case actionMisclassified(String)
    /// An event kind with no trigger.
    case kindWithoutTrigger(String)
    /// A journal source no kind reads.
    case sourceWithoutKind(ArrivalSource)
    /// A required member whose leaf has no synthesis rule.
    case leafWithoutRule(tool: String, member: String)
    /// A needs-user reason whose destination the kit cannot open.
    case reasonWithoutDestination(String)
    /// A needs-user reason the host's `answerNeedsUser` cannot answer.
    case reasonWithoutAnswer(String)

    /// The gap as a failure names it.
    var description: String {
        switch self {
        case .gateCaseWithoutFixture(let gate): "gate case \(gate.rawValue) has no declaring fixture"
        case .gateWithoutWitness(let tool, let gate): "\(tool)'s gate \(gate) has no witness that makes it hold"
        case .actionMisclassified(let classification): "\(classification): no falsifier reaches that side"
        case .kindWithoutTrigger(let kind): "event kind \(kind) has no trigger"
        case .sourceWithoutKind(let source): "journal source \(source) is read by no kind"
        case .leafWithoutRule(let tool, let member): "\(tool).\(member) has no synthesis rule"
        case .reasonWithoutDestination(let reason): "needs-user reason \(reason) has no destination the kit opens"
        case .reasonWithoutAnswer(let reason): "needs-user reason \(reason) has no answer answerNeedsUser carries out"
        }
    }
}

/// A gate case of 5.6 without its values (AA-T16): what a declaring fixture and a witness each cover. Read from a
/// descriptor's gates by exhaustive switches, so a new gate case does not compile here until it has its case.
enum GateCase: String, Sendable, Hashable, CaseIterable {
    /// `AccountGate.action`.
    case action
    /// `RoomGate.membership`.
    case membership
    /// `RoomGate.pendingInvite`.
    case pendingInvite
    /// `RoomGate.sendEvent`.
    case sendEvent
    /// `RoomGate.sendState`.
    case sendState
    /// `RoomGate.power`.
    case power

    /// The gate cases `tool` declares, its account gates' and its room gates'.
    static func declared(by tool: AccessToolDescriptor) -> [GateCase] {
        let accounts = tool.accountGates.map { gate -> GateCase in
            switch gate {
            case .action: .action
            }
        }
        let rooms = tool.roomGates.map { room -> GateCase in
            switch room.gate {
            case .membership: .membership
            case .pendingInvite: .pendingInvite
            case .sendEvent: .sendEvent
            case .sendState: .sendState
            case .power: .power
            }
        }
        return accounts + rooms
    }
}

/// The server facts of `AccountActionWitness`'s falsifiers (17.6): the newest and the minimum version a guest meets, and
/// a server that withholds every account fact it can (the profile fields, the password and contact changes through
/// `/capabilities`, and an OAuth server with no account page through its auth metadata).
enum ServerRewrite {
    /// A server advertising every version up to the newest any guest rule names.
    static let newest = SupportedVersions(versions: (1...19).map { "v1.\($0)" })
    /// A server at the spec's minimum (`spec-minimum`).
    static let minimum = SupportedVersions(versions: ["v1.1"])

    /// The account-management policy of the withholding server.
    static func policy() throws -> AccountManagementPolicy {
        let capabilities = try ServerCapabilities(
            json: view([
                "capabilities": [
                    "m.profile_fields": ["enabled": false], "m.set_displayname": ["enabled": false], "m.set_avatar_url": ["enabled": false],
                    "m.change_password": ["enabled": false], "m.3pid_changes": ["enabled": false],
                ]
            ]))
        let metadata = try AuthServerMetadata(
            json: view([
                "issuer": "https://auth.fabric.test/", "authorization_endpoint": "https://auth.fabric.test/authorize",
                "token_endpoint": "https://auth.fabric.test/token",
            ]))
        return AccountManagementPolicy(versions: .known(newest), capabilities: .known(capabilities), authMetadata: .known(metadata))
    }

    /// The JSON view of `value`.
    private static func view(_ value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }
}

extension GateWitness {
    /// The witness of every gate case `descriptor` declares (agent access 17.6), read from its descriptors only.
    static func witnesses(of descriptor: AccessToolDescriptor) throws -> [GateWitness] {
        let rooms = try descriptor.roomGates.map { room -> GateWitness in
            switch room.gate {
            case .membership(let allowed):
                .membership(
                    Set(
                        try allowed.map { membership in
                            guard let known = WitnessMembership(rawValue: membership.rawValue) else {
                                throw GateWitnessFailure.unknownMembership(membership.rawValue)
                            }
                            return known
                        }))
            case .pendingInvite: .pendingInvite
            case .sendEvent(let type): .sendEvent(type.rawValue)
            case .sendState(let type): .sendState(type.rawValue)
            case .power(let action): .power(action.rawValue)
            }
        }
        let accounts = descriptor.accountGates.map { account -> GateWitness in
            switch account {
            case .action(let action): .action(action)
            }
        }
        return rooms + accounts
    }
}
