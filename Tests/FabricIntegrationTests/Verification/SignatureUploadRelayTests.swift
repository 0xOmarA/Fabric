import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Signature uploads after a verification (C68; EI 1.24 step 1, E6) over the in-memory to-device relay: Fabric,
/// holding the self-signing key, verifies a new own device (a relay driver, SAS by vodozemac) and signs it; success is
/// reported only once `/keys/query` shows the signature. The relay stores uploaded signatures, loses one upload's answer
/// or refuses it as the test scripts; time is the manual clock, so a retry's backoff passes when the test moves it.
/// Weaker oracle for signature acceptance: the relay stores what it is given, where tuwunel checked the signature; here
/// vodozemac checks the stored signature against the identity's self-signing key instead.
@Suite(.scratchDirectory)
struct SignatureUploadRelayTests {
    /// The relay stores the first signature upload and its answer is lost: the flow is not verified yet; once the
    /// retry's backoff passes on the clock the upload is sent again with the same bytes, then the read-back (the first
    /// `/keys/query` after the uploads) finds the signature, and only then does the flow end verified, refreshing alice's
    /// device list (the second query), the relay holding a self-signing signature on the new device that vodozemac
    /// accepts.
    @Test func lostSignatureUploadAnswerIsUploadedAgainAndVerifiedOnlyAfterTheReadBack() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let newcomer = try await Self.newcomerOfAVerifier(scenario)
            scenario.relay.answerSignatureUploads([.acceptAndLoseTheAnswer])
            let run = try await RelaySas.driverRequests(scenario, with: newcomer, txn: "lost-upload-answer")

            let requestsBefore = scenario.relay.requests.count

            // Act
            try await run.driverSendsMac([MacEntry(id: "ed25519:\(newcomer.device.rawValue)", value: newcomer.deviceKey)])
            let afterTheLostAnswer = try await scenario.device.phase(run.flow)
            let retry = try #require(scenario.time.nextDeadline)
            await scenario.time.advance(by: retry.after)
            try await scenario.device.settle()

            // Assert
            let uploads = scenario.relay.requests(to: "keys/signatures/upload")
            let keyRequests = scenario.relay.requests.dropFirst(requestsBefore).map(\.path).filter { $0.hasSuffix("/keys/signatures/upload") || $0.hasSuffix("/keys/query") }
            #expect(afterTheLostAnswer?.isOpen == true)
            #expect(
                keyRequests == [
                    ToDeviceRelay.client + "keys/signatures/upload", ToDeviceRelay.client + "keys/signatures/upload", ToDeviceRelay.client + "keys/query",
                    ToDeviceRelay.client + "keys/query",
                ])
            #expect(uploads.count == 2)
            #expect(uploads.first?.body == uploads.last?.body)
            #expect(
                try await scenario.device.phase(run.flow)
                    == .done(.verified(VerifiedSubjects(user: scenario.alice, device: newcomer.device, masterKey: nil))))
            #expect(try await scenario.listsSelfSigningSignature(on: newcomer.device))
        }
    }

    /// The relay refuses the signature (`failures` with `M_INVALID_SIGNATURE`): the flow ends with the typed failure,
    /// never verified, after one upload, and the relay holds no signature on the new device.
    @Test func refusedSignatureEndsTheFlowWithItsTypedFailureOverTheRelay() async throws {
        try await RelayScenario.with { scenario in
            // Arrange
            let newcomer = try await Self.newcomerOfAVerifier(scenario)
            scenario.relay.answerSignatureUploads([
                .refuse([
                    JSONKey(scenario.alice.rawValue): [JSONKey(newcomer.device.rawValue): ["errcode": "M_INVALID_SIGNATURE", "error": "Invalid signature"]]
                ])
            ])
            let run = try await RelaySas.driverRequests(scenario, with: newcomer, txn: "refused-upload")

            // Act
            try await run.driverSendsMac([MacEntry(id: "ed25519:\(newcomer.device.rawValue)", value: newcomer.deviceKey)])

            // Assert
            #expect(try await scenario.device.phase(run.flow) == .done(.failed(.signatureRejected(try ErrorCode("M_INVALID_SIGNATURE")))))
            #expect(scenario.relay.requests(to: "keys/signatures/upload").count == 1)
            #expect(!scenario.relay.signatures(of: newcomer.device, of: scenario.alice).contains("ed25519:\(scenario.identity.selfSigning.publicKey.base64)"))
        }
    }

    /// Fabric as a verifier (holding the identity's keys, a holder device signed) and a new, unsigned device of alice,
    /// which Fabric tracks.
    private static func newcomerOfAVerifier(_ scenario: RelayScenario) async throws -> RelayDriver {
        try await scenario.fabricAsVerifier(holder: try await scenario.driver("HOLDERDEV"))
        let newcomer = try await scenario.driver("NEWCOMERDEV")
        try await newcomer.publish(signedBy: nil)
        try await scenario.device.track([scenario.alice])
        return newcomer
    }
}
