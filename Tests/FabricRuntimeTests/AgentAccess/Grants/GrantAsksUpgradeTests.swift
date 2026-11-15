import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The ask options of a grant (owner's rule: a program asks before it does what other people see): a new grant asks
/// about every kind; a grant written before the six asks (the options' first form, `agent_access` version 2) opens with
/// every ask on whatever it said, so a program approved then asks afterwards; the second form keeps each choice; a body
/// missing a choice is refused, never read as asking less; and an older build's decoder cannot open the second form, so
/// it ignores such a grant rather than serving it without its asks.
@Suite(.scratchDirectory)
struct GrantAsksUpgradeTests {
    /// The first form as a build before the six asks sealed it: neither choice asked, as its defaults were.
    static let firstForm = #"{"encrypted":"excluded","new_people":"dontAsk","joining":"dontAsk","files":"dontAsk","sends":"silent","pushes":"off"}"#

    /// The defaults ask about every kind; the first form opens with every ask on and its other options kept.
    @Test func firstFormOpensWithEveryAskOn() throws {
        // Arrange
        let document = try JSONDocument.parse(Array(Self.firstForm.utf8))

        // Act
        let options = try GrantOptions(json: document.root)

        // Assert
        #expect(GrantOptions.defaults.asks == .everything)
        #expect(options.asks == .everything)
        #expect(AskKind.allCases.allSatisfy { options.asks[$0] == .ask })
        #expect(options.encrypted == .excluded)
        #expect(options.files == .dontAsk)
        #expect(options.sends == .silent)
    }

    /// The second form keeps each choice through a seal's encoding, holds no `new_people` beside the options, and an
    /// older build's decoder (which requires it) refuses it.
    @Test func secondFormKeepsEachChoiceAndAnOlderDecoderRefusesIt() throws {
        // Arrange
        let options = GrantOptions.defaults.with(asks: AskChoices(notAsked: [.renaming, .displayName]))

        // Act
        let encoded = options.jsonValue().encoded()
        let reopened = try GrantOptions(json: try JSONDocument.parse(encoded).root)
        let older = try? OlderGrantOptions(json: try JSONDocument.parse(encoded).root)

        // Assert
        #expect(reopened == options)
        #expect(reopened.asks[.renaming] == .dontAsk)
        #expect(reopened.asks[.newPeople] == .ask)
        #expect(older == nil)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("\"new_people\":\"ask\",\"joining\""))
    }

    /// An `asks` object missing one kind, or holding an unknown value, is refused as a whole.
    @Test func incompleteAsksAreRefused() throws {
        // Arrange
        let missing = #"{"encrypted":"included","asks":{"new_people":"ask","creating":"ask","joining":"ask","invitations":"ask","renaming":"ask"},"files":"ask","sends":"notify","pushes":"off"}"#
        let unknown = #"{"encrypted":"included","asks":{"new_people":"maybe","creating":"ask","joining":"ask","invitations":"ask","renaming":"ask","display_name":"ask"},"files":"ask","sends":"notify","pushes":"off"}"#

        // Act
        let first = try? GrantOptions(json: try JSONDocument.parse(Array(missing.utf8)).root)
        let second = try? GrantOptions(json: try JSONDocument.parse(Array(unknown.utf8)).root)

        // Assert
        #expect(first == nil)
        #expect(second == nil)
    }

    /// A registry whose `agent_access` module is at version 2 opens in this build at version 3; a grant sealed there in
    /// the first form, with neither ask on, verifies with every ask on, and the agent's grant directory reads it so.
    @Test func grantApprovedBeforeTheAsksAsksAboutEverythingAfterTheUpgrade() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "asks-upgrade"))
        let modules = try SchemaModuleSet([RegistryModule.self, AccountLockModule.self, DevicePreferenceModule.self, AgentAccessModuleVersionTwo.self])
        _ = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: .host)
        let world = try await GrantWorld.make(at: paths)
        try await world.approve(on: [GrantWorld.alice])
        let row = try #require(try await world.registry.snapshot().grants.first)
        let keys = AccessKeyring(account: GrantWorld.alice, source: world.sealing)
        let firstBody =
            #"{"scope":"readAndSend","options":\#(Self.firstForm),"consented_classes":["converse","read"],"granted_at":1000}"#
        let sealed = try keys.seal(Array(firstBody.utf8), column: .grantBody, rowKey: row.bodyRowKey)
        let raw = try await world.raw()
        try await raw.write { txn throws(StoreFailure) in
            try txn.execute(GrantRowEdit.body, .body(sealed.bytes, row.client.bytes, Array(GrantWorld.alice.rawValue.utf8)))
        }

        // Act
        let set = try await world.verified()
        let grant = try #require(set.grants[GrantWorld.claude.key]?.first)
        let version = try await raw.read { txn throws(StoreFailure) in try txn.query(ModuleVersionQuery.agentAccess, NoBindings()).first }

        // Assert
        #expect(version == 3)
        #expect(set.damaged.isEmpty)
        #expect(grant.body.options.asks == .everything)
        #expect(grant.body.options.encrypted == .excluded)
    }
}

/// The options decoder of a build before the six asks: it requires `new_people` and `joining`.
private struct OlderGrantOptions {
    /// Decodes as that build did.
    init(json: JSONView) throws(JSONDecodingError) {
        _ = try json.decode(EncryptedConversations.self, at: "encrypted")
        _ = try json.decode(AskFirst.self, at: "new_people")
        _ = try json.decode(AskFirst.self, at: "joining")
        _ = try json.decode(AskFirst.self, at: "files")
    }
}

/// `agent_access` as version 2 created it.
private enum AgentAccessModuleVersionTwo: SchemaModule {
    /// `agent_access`.
    static let id = SchemaModuleID.agentAccess
    /// Version 2.
    static let currentVersion = SchemaVersion.second
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Versions 1 and 2's tables.
    static let creation = AgentAccessModule.versionOne + AgentAccessModule.versionTwo
    /// Version 1 to 2.
    static let steps = [MigrationStep(from: .first, statements: AgentAccessModule.versionTwo, followUp: .schemaOnly)]
}

/// The version `schema_module` records for `agent_access`.
private enum ModuleVersionQuery: StoreQuery {
    /// Its version.
    case agentAccess

    /// None.
    typealias Bindings = NoBindings
    /// The version.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT version FROM schema_module WHERE module = 'agent_access'" }
    /// `agent_access`, whose row it reads.
    var module: SchemaModuleID { .agentAccess }
}
