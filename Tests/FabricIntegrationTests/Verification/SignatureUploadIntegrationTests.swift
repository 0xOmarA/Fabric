import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Signature uploads after a verification (C68; EI 1.24 step 1, E6): Fabric, holding the self-signing key,
/// verifies a new own device (the vodozemac driver) and signs it; success is reported only once `/keys/query`
/// shows the signature. tuwunel verifies the signature over canonical JSON (L1); the fault proxy drops or
/// replaces the upload's answer.
@Suite(.scratchDirectory)
struct SignatureUploadIntegrationTests {
    /// The proxy forwards the first signature upload and drops its answer: the upload is sent again with the same
    /// bytes, the read-back finds the signature, and only then does the flow end verified; the server holds the
    /// self-signing key's signature on the driver's device.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func droppedSignatureUploadResponseRetriesUntilReadBack() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let verifier = try await scenario.fabricAsVerifier()
            let newcomer = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            try await scenario.device.track([scenario.alice.userID])
            let upload = ProxyMatch.exactPath("/_matrix/client/v3/keys/signatures/upload", method: .post)
            _ = try await scenario.proxy.addRule(upload, .dropAfterForward, times: 1)
            let run = try await DriverRequestRun.throughMacs(scenario, driver: newcomer, txn: "dropped-upload")

            // Act
            try await scenario.device.waitForPhase(run.flow, "verified") { if case .done = $0 { true } else { false } }

            // Assert
            await newcomer.nio.stop()
            await verifier.holder.nio.stop()
            let uploads = try await scenario.proxy.log().filter { $0.method == "POST" && $0.path.hasSuffix("/keys/signatures/upload") }
            #expect(uploads.count == 2)
            #expect(
                try await scenario.device.flow(run.flow)?.phase
                    == .done(.verified(VerifiedSubjects(user: scenario.alice.userID, device: newcomer.account.deviceID, masterKey: nil))))
            #expect(
                try await scenario.serverSignatures(of: scenario.alice.userID, device: newcomer.account.deviceID)
                    .contains("ed25519:\(verifier.identity.selfSigning)"))
        }
    }

    /// The server refuses the signature (`failures` with `M_INVALID_SIGNATURE`): the flow ends with the typed
    /// failure, never verified, and the server holds no signature on the driver's device.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func rejectedSignatureShowsTypedFailure() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let verifier = try await scenario.fabricAsVerifier()
            let newcomer = try await scenario.driver(try await scenario.anotherDevice(of: scenario.alice))
            try await scenario.device.track([scenario.alice.userID])
            let refusal: JSONValue = [
                "failures": [
                    JSONKey(scenario.alice.userID.rawValue): [
                        JSONKey(newcomer.account.deviceID.rawValue): ["errcode": "M_INVALID_SIGNATURE", "error": "Invalid signature"]
                    ]
                ]
            ]
            let upload = ProxyMatch.exactPath("/_matrix/client/v3/keys/signatures/upload", method: .post)
            _ = try await scenario.proxy.addRule(upload, .replace(ReplacementResponse(status: 200, body: .json(refusal)), forward: .never))
            let run = try await DriverRequestRun.throughMacs(scenario, driver: newcomer, txn: "rejected-upload")

            // Act
            try await scenario.device.waitForPhase(run.flow, "failed") { if case .done = $0 { true } else { false } }

            // Assert
            await newcomer.nio.stop()
            await verifier.holder.nio.stop()
            #expect(try await scenario.device.flow(run.flow)?.phase == .done(.failed(.signatureRejected(try ErrorCode("M_INVALID_SIGNATURE")))))
            #expect(
                !(try await scenario.serverSignatures(of: scenario.alice.userID, device: newcomer.account.deviceID)
                    .contains("ed25519:\(verifier.identity.selfSigning)")))
        }
    }
}
