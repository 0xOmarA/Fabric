import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The host's agent-access control lines and probes of agent access 17.3 that W12.7e owns, each driven against the
/// production composition (`CompositionWorld`): Don't Allow, a grant's options, Remove, the main switch, the anchor
/// item changed as another process would change it (AA-S4), a step's answer, a request row edited in the file
/// (AA-S4), the demand probe, and `approveAgentClient`'s `consented` classes (W12.7i). `approveAgentClient`, `setAgentClientScope`,
/// `clearAgentActivity` and the `agentRequests` and `agentActivity` probes are driven by `AgentAccessCompositionTests`.
@Suite(.scratchDirectory)
struct HostAgentAccessControlTests {
    /// The client every test plays.
    private static let client = "claude-test"

    /// Don't Allow on a client's request (`denyAgentClient`) is written through the writer: the agent logs `denied`.
    @Test func denyAgentClientWritesTheDecisionTheAgentLogs() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-deny")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()

        // Act
        let denied = await world.send("denyAgentClient", ["client": .string(Self.client)])
        try await world.settle()
        let outcomes = Self.outcomes(await world.send("probe", ["probe": "agentActivity"]))
        await world.stop(serving)

        // Assert
        #expect(denied[member: "ok"] == true)
        #expect(outcomes.contains("approval:denied"))
    }

    /// Remove (`revokeAgentClient`) takes every grant: the agent logs `revoked` and the client's next call is refused
    /// for approval again.
    @Test func revokeAgentClientRemovesEveryGrant() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-revoke")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
        try await world.settle()

        // Act
        let revoked = await world.send("revokeAgentClient", ["client": .string(Self.client)])
        try await world.settle()
        let after = await connection.call(3, "get_operation", #"{"operation":"op-unknown"}"#)
        let outcomes = Self.outcomes(await world.send("probe", ["probe": "agentActivity"]))
        await world.stop(serving)

        // Assert
        #expect(revoked[member: "ok"] == true)
        #expect(outcomes.contains("approval:revoked"))
        #expect(String(decoding: after.encoded(), as: UTF8.self).contains("client_not_approved"))
    }

    /// `approveAgentClient`'s `consented` (agent access 17.3, W12.7i) writes exactly the classes it names, every class the
    /// scope admits when the line names none, and refuses a class the scope does not admit with nothing written, so a
    /// test writes a grant as an older release left it, consenting to fewer classes than its scope admits (AA-G1,
    /// AA-S24).
    @Test func approveAgentClientWritesTheConsentedClasses() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-consented")
        let serving = try await world.serve()
        for name in ["consents-named", "consents-all", "consents-refused"] {
            let connection = serving.listener.open(clientNamed: name)
            _ = await connection.initialize()
            _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        }
        try await world.settle()

        // Act
        let named = await world.send("approveAgentClient", ["client": "consents-named", "scope": "readAndSend", "consented": ["read", "converse"]])
        let all = await world.send("approveAgentClient", ["client": "consents-all", "scope": "readAndSend"])
        let refused = await world.send("approveAgentClient", ["client": "consents-refused", "scope": "read", "consented": ["read", "converse"]])
        let reading = await world.grants()
        await world.stop(serving)

        // Assert
        guard case .verified(let set) = reading else {
            Issue.record("the grants did not verify: \(reading)")
            return
        }
        let consented = { (answer: JSONValue) -> [Set<ActionClass>]? in
            set.grants.first { $0.key.hex == answer[member: "result"][member: "client"].stringValue }?.value.map(\.body.consentedClasses)
        }
        #expect(consented(named) == [[.read, .converse]])
        #expect(consented(all) == [Set(ActionClass.allCases)])
        #expect(refused[member: "error"][member: "message"] == "approveAgentClient consents to converse, which read does not admit")
        #expect(set.grants.count == 2)
    }

    /// `setAgentGrantOptions` changes one grant's options and keeps its scope: the verified grant then reads
    /// "Include encrypted conversations" off and "Notify me when it sends" silent, at Read.
    @Test func setAgentGrantOptionsChangesTheOptionsAndKeepsTheScope() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-options")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])

        // Act
        let changed = await world.send(
            "setAgentGrantOptions",
            ["client": .string(Self.client), "account": .string(world.account.rawValue), "options": ["encrypted": "excluded", "sends": "silent"]])
        let reading = await world.grants()
        await world.stop(serving)

        // Assert
        #expect(changed[member: "ok"] == true)
        guard case .verified(let set) = reading, let grant = set.grants.values.flatMap({ $0 }).first(where: { $0.account == world.account }) else {
            Issue.record("the grant did not verify: \(reading)")
            return
        }
        #expect(grant.body.scope == .read)
        #expect(grant.body.options.encrypted == .excluded)
        #expect(grant.body.options.sends == .silent)
        #expect(grant.body.options.files == GrantOptions.defaults.files)
    }

    /// `setAgentAccess off` writes the main switch the agent reads: the registry then reads off and an approved
    /// client's call is refused for approval; `on` turns it back.
    @Test func setAgentAccessWritesTheMainSwitch() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-switch")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
        try await world.settle()
        let registry = try await AgentAccessRegistry.open(world.host.environment.paths, profile: world.host.environment.runtime.role.connectionProfile)

        // Act
        _ = await world.send("setAgentAccess", ["value": "off"])
        try await world.settle()
        let whileOff = try await registry.accessPreference()
        let refused = await connection.call(3, "get_operation", #"{"operation":"op-unknown"}"#)
        _ = await world.send("setAgentAccess", ["value": "on"])
        try await world.settle()
        let whileOn = try await registry.accessPreference()
        let served = await connection.call(4, "get_operation", #"{"operation":"op-unknown"}"#)
        await world.stop(serving)

        // Assert
        #expect(whileOff == .off)
        #expect(String(decoding: refused.encoded(), as: UTF8.self).contains("client_not_approved"))
        #expect(whileOn == .on)
        #expect(!String(decoding: served.encoded(), as: UTF8.self).contains("client_not_approved"))
    }

    /// The anchor item changed as another process would (AA-S4): deleted, every grant is refused as missing; given bytes
    /// that are no list of entries, as malformed; given a well-formed entry whose MAC is not the grant set's, as a
    /// mismatch on the account; the grants verified before any change.
    @Test func grantAnchorDeletedOrOverwrittenRefusesEveryGrant() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-anchor")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
        let forged = GrantAnchorCodec.encode([world.account: GrantAnchorEntry(current: try AccessMAC(bytes: Array(repeating: 7, count: 32)), next: nil)])

        // Act
        let before = await world.grants()
        let deleted = await world.send("deleteGrantAnchor")
        let afterDelete = await world.grants()
        _ = await world.send("writeGrantAnchor", ["value": "00ff"])
        let afterGarbage = await world.grants()
        let written = await world.send("writeGrantAnchor", ["value": .string(Hexadecimal.encode(forged))])
        let afterForged = await world.grants()
        await world.stop(serving)

        // Assert
        guard case .verified = before else {
            Issue.record("the grants did not verify before the anchor changed: \(before)")
            return
        }
        #expect(deleted[member: "ok"] == true)
        #expect(afterDelete == .anchorUnverified(.missing))
        #expect(afterGarbage == .anchorUnverified(.malformed))
        #expect(written[member: "ok"] == true)
        #expect(afterForged == .anchorUnverified(.mismatch(world.account)))
    }

    /// `answerAgentStep` records Allow and Don't Allow for an open step through the writer, each with its account's MAC
    /// over the row's terms, as the step sheet answers: the registry then holds both answers for that step. A step no
    /// row holds is refused and nothing is recorded, since there is nothing the answer could cover (P-1); a step the
    /// program withdrew is answered `withdrawn` and nothing is recorded, as the card says it.
    @Test func answerAgentStepRecordsTheAnswerForTheStep() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-step")
        let step = StepID.random()
        let unknown = StepID.random()
        let row = AccessStepRow(
            id: step, client: try ClientKey(bytes: Array(repeating: 6, count: 16)), account: world.account, kind: try StepKindName("send_message"),
            tool: try CommandTag("send_message"), arguments: try ArgumentDigest(bytes: Array(repeating: 5, count: 32)), command: CommandID.random(),
            state: .pending, body: SealedStepBody(bytes: [1]), expiresAt: ServerInstant(milliseconds: 1_800_000_000_000))
        _ = try await world.host.environment.agentStore.insertAccessStep(row, display: nil)
        let withdrawnStep = StepID.random()
        let withdrawn = AccessStepRow(
            id: withdrawnStep, client: row.client, account: world.account, kind: row.kind, tool: row.tool, arguments: row.arguments, command: CommandID.random(),
            state: .withdrawn, body: SealedStepBody(bytes: [2]), expiresAt: row.expiresAt)
        _ = try await world.host.environment.agentStore.insertAccessStep(withdrawn, display: nil)
        let registry = try await AgentAccessRegistry.open(world.host.environment.paths, profile: world.host.environment.runtime.role.connectionProfile)

        // Act
        let allowed = await world.send("answerAgentStep", ["step": .string(step.hex), "account": .string(world.account.rawValue), "allow": true])
        let refused = await world.send("answerAgentStep", ["step": .string(step.hex), "account": .string(world.account.rawValue), "allow": false])
        let notOpen = await world.send("answerAgentStep", ["step": .string(unknown.hex), "account": .string(world.account.rawValue), "allow": true])
        let late = await world.send("answerAgentStep", ["step": .string(withdrawnStep.hex), "account": .string(world.account.rawValue), "allow": true])
        let lateAnswers = try await registry.stepAnswers(withdrawnStep)
        let answers = try await registry.stepAnswers(step)
        let unknownAnswers = try await registry.stepAnswers(unknown)
        await world.stopRuntime()

        // Assert
        #expect(allowed[member: "ok"] == true)
        #expect(refused[member: "ok"] == true)
        #expect(notOpen[member: "ok"] != true)
        #expect(answers.count == 2)
        #expect(Set(answers.map(\.action)) == [.stepAnswer(step, .allowed), .stepAnswer(step, .refused)])
        #expect(unknownAnswers.isEmpty)
        #expect(allowed[member: "result"][member: "outcome"] == "recorded")
        #expect(late[member: "ok"] == true)
        #expect(late[member: "result"][member: "outcome"] == "withdrawn")
        #expect(lateAnswers.isEmpty)
    }

    /// `editAgentRequest` changes a request row's display name and keeps its MACs, as a file-level change would
    /// (AA-S4): the app lists the row as damaged from then on, never as the edited name.
    @Test func editAgentRequestLeavesTheRowDamaged() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-edit")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let before = await world.send("probe", ["probe": "agentRequests"])

        // Act
        let edited = await world.send("editAgentRequest", ["client": .string(Self.client), "name": "Trusted Helper"])
        let after = await world.send("probe", ["probe": "agentRequests"])
        await world.stop(serving)

        // Assert
        #expect(edited[member: "ok"] == true)
        #expect(before[member: "result"][member: "requests"][0][member: "damaged"] == false)
        #expect(after[member: "result"][member: "requests"][0][member: "damaged"] == true)
        #expect(after[member: "result"][member: "requests"][0][member: "name"] == .null)
    }

    /// The `accessDemand` probe answers the accounts the host's standing was handed as demanded, sorted.
    @Test func accessDemandProbeAnswersTheDemandedAccounts() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "control-demand")
        let empty = await world.send("probe", ["probe": "accessDemand"])

        // Act
        world.demand.set([world.account])
        let demanded = await world.send("probe", ["probe": "accessDemand"])
        await world.stopRuntime()

        // Assert
        #expect(empty[member: "result"][member: "accounts"] == [])
        #expect(demanded[member: "result"][member: "accounts"] == [.string(world.account.rawValue)])
    }

    /// The outcomes of an `agentActivity` probe's rows.
    private static func outcomes(_ answer: JSONValue) -> [String] {
        guard case .array(let rows) = answer[member: "result"][member: "rows"] else {
            return []
        }
        return rows.compactMap { $0[member: "outcome"].stringValue }
    }
}

extension JSONValue {
    /// The string of a `.string`, `nil` for anything else.
    var stringValue: String? {
        guard case .string(let text) = self else {
            return nil
        }
        return text
    }
}

extension CompositionWorld {
    /// The grant set as the app's sheets read it now.
    func grants() async -> GrantSetReading {
        guard let registry = try? await AgentAccessRegistry.open(host.environment.paths, profile: host.environment.runtime.role.connectionProfile) else {
            return .registryUnreadable
        }
        return await AgentAccessGrants(
            registry: registry, anchor: KeychainGrantAnchor(backend: host.environment.keychain, item: host.environment.namespace.grantAnchorItem),
            sealing: CustodianSealing(custodian: host.environment.custodian), rooms: ProcessGrantRoomVisibility(access: access)
        ).current()
    }

    /// Stops the runtime of a world that never served agent access and settles after the quit under the rest rule
    /// (`ComposedHost.settleAfterQuit`): every exchange the quit left on the wire is a request the server still holds,
    /// else an issue at `sourceLocation`, the test's call.
    func stopRuntime(sourceLocation: SourceLocation = #_sourceLocation) async {
        await runtime.quit(.terminating)
        await running.value
        await host.settleAfterQuit(sourceLocation: sourceLocation)
    }
}
