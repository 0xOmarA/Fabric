import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// An accept held for the starting device's keys and released by the next `/keys/query` the device's own engine runs
/// (EI 1.14, 1.24), over the in-memory to-device relay: the query kind the device registers tells its verification
/// service of every answer it records, as the account's composition wires it. Level L2 for the commitment (vodozemac
/// computes it from Fabric's key and the start as sent), L3 for the framework messages and the key endpoints (weaker
/// oracle: the test's reading of the spec).
@Suite(.scratchDirectory)
struct HeldAcceptRelayTests {
    /// Bob's laptop sends a request-less start before the server lists it, so the query the start asks for answers Bob's
    /// list without it. The server then lists the laptop and reports Bob's list changed, and the user accepts before the
    /// device's query of that change has run (one write marks the list dirty, as the change's sync does, and accepts):
    /// the accept is held, the query the engine runs next lists the laptop, and its answer releases the accept. The
    /// laptop gets exactly one `m.key.verification.accept` and no cancel, and the accept's commitment is vodozemac's for
    /// Fabric's key and the start as the laptop sent it.
    @Test func anAcceptHeldForAChangedListGoesOutWithTheAnswerOfTheEnginesNextQuery() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let bob = try UserId("@bob:fabric.test")
            let laptop = try await scenario.driver("BOBLAPTOP", of: bob)
            let start: JSONValue = [
                "transaction_id": "held-1", "from_device": .string(laptop.device.rawValue), "method": "m.sas.v1",
                "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
                "short_authentication_string": ["decimal", "emoji"],
            ]
            laptop.send("m.key.verification.start", content: start)
            try await scenario.device.sync()
            let queriesBefore = scenario.relay.requests(to: "keys/query").count
            try await laptop.publish(signedBy: nil)
            let flow = try FlowID("held-1")
            let tracker = DeviceTracker(creator: scenario.device.creator)

            // Act
            let device = scenario.device
            let held = try await device.store.write { txn throws(StoreFailure) -> VerificationPhase? in
                try tracker.markDirty([bob], in: &txn)
                try device.service.perform(.accept, on: flow, in: &txn)
                guard case .found(let stored) = try VerificationFlowStore.flow(flow, own: device.own, in: txn) else {
                    return nil
                }
                return stored.state.phase
            }
            try await scenario.device.settle()
            let queriesAfter = scenario.relay.requests(to: "keys/query").count
            let accepts = laptop.received("m.key.verification.accept")
            let sas = try await scenario.oracle.newSas()
            laptop.send("m.key.verification.key", content: ["transaction_id": "held-1", "key": .string(sas.publicKey)])
            try await scenario.device.sync()
            let fabricKey = try #require(try laptop.last("m.key.verification.key", flow: "held-1").field("key")?.textValue)
            let expected = try await scenario.oracle.commitment(publicKey: fabricKey, start: start)
            let phase = try await scenario.device.phase(flow)

            // Assert
            guard case .sasNegotiating(.acceptHeld)? = held else {
                Issue.record("the accept must be held while Bob's changed list is due, not \(String(describing: held))")
                return
            }
            #expect(queriesAfter == queriesBefore + 1)
            #expect(accepts.map(\.transaction) == ["held-1"])
            #expect(accepts.first?.content.field("commitment")?.textValue == expected)
            #expect(laptop.received("m.key.verification.cancel").isEmpty)
            guard case .sasComparing? = phase else {
                Issue.record("the flow must show the codes once both keys are exchanged, not \(String(describing: phase))")
                return
            }
        }
    }
}
