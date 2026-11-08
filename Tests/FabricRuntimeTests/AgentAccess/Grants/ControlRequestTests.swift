import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Step answers and control requests (agent access 4.7, 11, AA-T28): the agent acts only on a row whose MAC verifies
/// under each covered account's control key, at the module's current generation, and only once.
@Suite(.scratchDirectory)
struct ControlRequestTests {
    /// The answered step.
    private static let step = try! StepID(bytes: Array(repeating: 4, count: 16))

    /// A step answer verifies only under its own account's key; a forged row with a wrong MAC is never returned.
    @Test func stepAnswersVerifyUnderTheirAccountsControlKey() async throws {
        // Arrange
        let world = try await GrantWorld.make("answers")
        try await world.writer.record(.allowed, to: Self.step, on: GrantWorld.alice)
        let forged = try ControlRequestID(bytes: Array(repeating: 1, count: 16))
        try await world.raw().write { txn throws(StoreFailure) in
            try txn.execute(RawControl.insert, .control(forged.bytes, 1, 0, Self.step.bytes, 2))
            try txn.execute(RawControl.mac, .mac(forged.bytes, Array(GrantWorld.bob.rawValue.utf8), Array(repeating: 0, count: 32)))
        }

        // Act
        let alice = try await world.grants.answer(to: Self.step, on: GrantWorld.alice)
        let bob = try await world.grants.answer(to: Self.step, on: GrantWorld.bob)

        // Assert
        #expect(alice == .allowed)
        #expect(bob == nil)
        #expect(world.signals.posted == [.agentAccessChanged])
    }

    /// AA-T28 `controlRequestsNeedTheirMacs`: a forget or clear request verifies only with every covered account's MAC,
    /// names the generation it was written at, and an edited file id, bound or generation no longer verifies.
    @Test func controlRequestsNeedTheirMacs() async throws {
        // Arrange
        let world = try await GrantWorld.make("controls")
        let file = AgentFileID(bytes: Array(repeating: 6, count: 16))
        try await world.writer.clearActivity(of: file, before: 40, accounts: [GrantWorld.alice, GrantWorld.bob])
        let keys = [GrantWorld.alice, GrantWorld.bob].map { AccessKeyring(account: $0, source: world.sealing) }

        // Act
        let request = try #require(try await world.registry.controlRequests().first)
        let generation = try await world.registry.generation()
        let editedBound = ControlRequest(id: request.id, action: .clearActivity(file: file, beforeSeq: 4_000), generation: request.generation, macs: request.macs)
        let editedFile = ControlRequest(
            id: request.id, action: .clearActivity(file: AgentFileID(bytes: Array(repeating: 8, count: 16)), beforeSeq: 40), generation: request.generation,
            macs: request.macs)
        let editedGeneration = ControlRequest(id: request.id, action: request.action, generation: request.generation + 1, macs: request.macs)
        let missingBob = ControlRequest(id: request.id, action: request.action, generation: request.generation, macs: request.macs.filter { $0.key == GrantWorld.alice })

        // Assert
        #expect(request.action == .clearActivity(file: file, beforeSeq: 40))
        #expect(request.generation == generation)
        #expect(request.verifies(for: keys))
        #expect(!editedBound.verifies(for: keys))
        #expect(!editedFile.verifies(for: keys))
        #expect(!editedGeneration.verifies(for: keys))
        #expect(!missingBob.verifies(for: keys))
        #expect(missingBob.verifies(for: [keys[0]]))
    }

    /// A newer request of one kind replaces the older one, and an approval written after a forget request moves the
    /// generation past the one it names.
    @Test func laterWritesMoveTheGenerationPastAPendingRequest() async throws {
        // Arrange
        let world = try await GrantWorld.make("generation")
        let file = AgentFileID(bytes: Array(repeating: 6, count: 16))
        try await world.writer.clearActivity(of: file, before: 10, accounts: [GrantWorld.alice])
        try await world.writer.clearActivity(of: file, before: 20, accounts: [GrantWorld.alice])

        // Act
        let requests = try await world.registry.controlRequests()
        try await world.approve(on: [GrantWorld.alice])
        let generation = try await world.registry.generation()

        // Assert
        #expect(requests.map(\.action) == [.clearActivity(file: file, beforeSeq: 20)])
        #expect(try #require(requests.first).generation < generation)
    }
}

/// Raw `access_control` writes, as a process that edits `registry.sqlite` makes them.
private enum RawControl: StoreStatement {
    /// A step-answer row.
    case insert
    /// One MAC.
    case mac

    /// The values.
    typealias Bindings = RawControlBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT INTO access_control (request_id, kind, generation, step_id, answer) VALUES (?, ?, ?, ?, ?)"
        case .mac: "INSERT INTO access_control_mac (request_id, account_key, mac) VALUES (?, ?, ?)"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// The parameters of `RawControl`.
private enum RawControlBindings: SQLBindable {
    /// Request, kind, generation, step, answer.
    case control([UInt8], Int64, Int64, [UInt8], Int64)
    /// Request, account, MAC.
    case mac([UInt8], [UInt8], [UInt8])

    /// Binds in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .control(let id, let kind, let generation, let step, let answer): try Parameters(id, kind, generation, step, answer).bind(to: &cursor)
        case .mac(let id, let account, let mac): try Parameters(id, account, mac).bind(to: &cursor)
        }
    }
}
