import FabricAccount
import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import Testing

/// AA-T16 `kitCoversEveryGateCaseEventKindAndLeaf` (agent access 17.5; W12.7i), without a server, beside
/// `GenericKitTests`, since the witness and trigger tables, `ArgumentSynthesis`'s rules and the generated index live in
/// the kit's `Support/`, which no other test target imports: over the fixture host's catalog (production's tools, kinds
/// and resources, then the fixtures'), a new gate case, `AccountAction`, event kind, journal source, leaf or needs-user
/// reason fails here until the kit covers it, apart from the gaps `KitCoverage.owed` names with the package that closes
/// each. The leak-probe leg (every `AgentReadable` type a probe in the generated index) is W12.8's. A second test feeds
/// each check a table with one hole, so each check is shown to find what it claims to.
struct KitCoverageTests {
    /// Every gate case has a declaring fixture and every declared gate a witness that makes it hold; every
    /// `AccountAction`'s classification names a side a falsifier reaches; every event kind has a trigger and every journal
    /// source a kind; every required member's leaf has a synthesis rule; every needs-user reason a park gives, and every
    /// one a registered kind declares its readings return, has a destination and an answer `answerNeedsUser` carries out,
    /// over samples that read back as every `ParkCase` and, for a document that needs attention, every `DocumentCase`.
    @Test func kitCoversEveryGateCaseEventKindAndLeaf() throws {
        // Arrange
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
        let fixtures = try AccessCatalog(entries: FixtureCatalog.entries)
        let table = try AgentAccessKinds.table()
        let kinds = table.commandKinds
        let reasons = try KitCoverage.parkReasons()
        let documents = reasons.compactMap { reason -> DocumentCase? in
            if case .documentNeedsAttention(let key) = reason { DocumentCase(key) } else { nil }
        }

        // Act
        var gaps = KitCoverage.gateCasesWithoutAFixture(declaredByFixtures: Set(fixtures.descriptors.flatMap(GateCase.declared(by:))))
        for tool in catalog.descriptors {
            gaps += KitCoverage.gatesWithoutAWitness(of: tool.name.rawValue) { try GateWitness.witnesses(of: tool) }
            gaps += KitCoverage.leavesWithoutARule(of: tool.name.rawValue, inputSchema: try Self.view(tool.inputSchema))
        }
        gaps += try KitCoverage.misclassifiedActions(AccountActionWitness.of)
        gaps += KitCoverage.kindsWithoutATrigger(catalog.eventKinds.map(\.name.rawValue), triggers: Set(EventTrigger.allCases.map(\.kind) + [GapTrigger.kind]))
        gaps += KitCoverage.sourcesWithoutAKind(catalog.eventKinds.map(\.arrivals.sources))
        gaps += KitCoverage.reasonsWithoutARoute(try KitCoverage.parkedStatuses() + KitCoverage.declaredStatuses(table.needsUserReasons), kinds: kinds)

        // Assert
        #expect(Set(gaps).subtracting(KitCoverage.owed).map(\.description).sorted() == [])
        #expect(!catalog.eventKinds.isEmpty)
        #expect(try KitCoverage.parkedStatuses().contains { if case .needsUser = $0.status { true } else { false } })
        #expect(Set(reasons.map(ParkCase.init)) == Set(ParkCase.allCases))
        #expect(Set(documents) == Set(DocumentCase.allCases))
        #expect(table.needsUserReasons.values.contains { $0.contains(.park) })
    }

    /// Each check finds the one hole of a table built with it: a gate case no fixture declares, a membership set no
    /// witness can make hold, a classification of every action as universal, a kind with no trigger, a source no kind
    /// reads, a required array member, a needs-user reason that names another intent and a kind nobody registered, a
    /// kind declaring a record's reason whose answer is a kind nobody registered (any record sheet name is a destination
    /// the test host resolves, so only the answer is a hole, and a record answered by a registered kind has none), and a kind declaring its own park's reason answered through
    /// the sheet of a park that does not wait for the user.
    @Test func eachCoverageCheckFindsItsHole() throws {
        // Arrange
        let declared = Set(GateCase.allCases).subtracting([.pendingInvite])
        let unreachable: () throws -> [GateWitness] = { [.power("ban"), .membership([])] }
        let schema = try Self.view(["type": "object", "properties": ["shape": ["type": "array"], "text": ["type": "string"]], "required": ["shape", "text"]])
        let parked = CommandID.random()
        let foreign = NeedsUserReason(
            wait: .forYouInFabric, sentence: "Kit hole.", destination: .parkedIntent(CommandID.random()), answer: .command(CommandKindID("kit.unregistered")))
        let record = RecordNeedsUser(wait: .forYouInFabric, sentence: "Kit record.", sheet: RecordSheetName("verification"), answer: CommandKindID("kit.unregistered"))
        let confirmed = RecordNeedsUser(wait: .forYouInFabric, sentence: "Kit record.", sheet: RecordSheetName("verification"), answer: CommandKindID("kit.confirm"))
        let ownPark = OwnParkNeedsUser(wait: WaitReasonName("kit_own_park"), sentence: "Kit park.", answer: .signedOut)

        // Act
        let gates = KitCoverage.gateCasesWithoutAFixture(declaredByFixtures: declared)
        let witnesses = KitCoverage.gatesWithoutAWitness(of: "kit_tool", unreachable)
        let actions = try KitCoverage.misclassifiedActions { _ in .universal }
        let triggers = KitCoverage.kindsWithoutATrigger(["message", "kit_kind"], triggers: ["message"])
        let sources = KitCoverage.sourcesWithoutAKind([Set(ArrivalSource.allCases).subtracting([.gap])])
        let leaves = KitCoverage.leavesWithoutARule(of: "kit_tool", inputSchema: schema)
        let reasons = KitCoverage.reasonsWithoutARoute([(parked, .needsUser(foreign))], kinds: [])
        let records = KitCoverage.reasonsWithoutARoute(try KitCoverage.declaredStatuses([CommandKindID("kit.kind"): [.record(record)]]), kinds: [])
        let answered = KitCoverage.reasonsWithoutARoute(
            try KitCoverage.declaredStatuses([CommandKindID("kit.kind"): [.record(confirmed)]]), kinds: [confirmed.answer])
        let ownParks = KitCoverage.reasonsWithoutARoute(try KitCoverage.declaredStatuses([CommandKindID("kit.kind"): [.ownPark(ownPark)]]), kinds: [])

        // Assert
        #expect(gates == [.gateCaseWithoutFixture(.pendingInvite)])
        #expect(witnesses == [.gateWithoutWitness(tool: "kit_tool", gate: "membership()")])
        #expect(actions.contains(.actionMisclassified("searchUsers as universal")))
        #expect(!actions.contains(.actionMisclassified("sendText as universal")))
        #expect(triggers == [.kindWithoutTrigger("kit_kind")])
        #expect(sources == [.sourceWithoutKind(.gap)])
        #expect(leaves == [.leafWithoutRule(tool: "kit_tool", member: "shape")])
        #expect(reasons == [.reasonWithoutDestination("for_you_in_fabric: Kit hole."), .reasonWithoutAnswer("for_you_in_fabric: Kit hole.")])
        #expect(records == [.reasonWithoutAnswer("for_you_in_fabric: Kit record.")])
        #expect(answered == [])
        #expect(ownParks == [.reasonWithoutAnswer("kit_own_park: Kit park.")])
    }

    /// The JSON view of `value`.
    private static func view(_ value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }
}
