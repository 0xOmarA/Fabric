import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The verification sheets of the bundled window (ES 1.8.11, EI 1.24): an open flow in the account's store gets
/// FabricUI's verification sheet, the user's answer is recorded as an `e2ee.verification` command the owner applies, and
/// the sheet follows the flow to its end.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct VerificationCompositionTests {
    /// An incoming request opens its sheet on the incoming-request screen; declining it is applied by the owner and the
    /// sheet shows the flow's end.
    @Test func incomingRequestOpensItsSheetAndDecliningEndsTheFlow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await Self.placeRequest(in: scene, account: account)
        }
        await open.scene.settle { open.window.verificationSheet.model != nil }
        let model = try #require(open.window.verificationSheet.model)
        let firstStep = model.state.step

        // Act
        model.perform(.cancel)
        await open.scene.settle {
            if case .finished = model.state.step { true } else { false }
        }
        let lastStep = model.state.step
        await open.close()

        // Assert
        #expect(firstStep == .incomingRequest)
        #expect(open.window.statistics.verificationSheets == 1)
        guard case .finished = lastStep else {
            Issue.record("the sheet does not show the flow's end")
            return
        }
    }

    /// A closed sheet is not shown again for its flow.
    @Test func closedSheetIsNotShownAgainForItsFlow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await Self.placeRequest(in: scene, account: account)
        }
        await open.scene.settle { open.window.verificationSheet.model != nil }
        let model = try #require(open.window.verificationSheet.model)

        // Act
        open.session.verifications.closed(model)
        let readsBefore = open.session.verifications.reads
        _ = try await open.session.actions.openDirectMessage(with: AppScene.alice)
        try await open.scene.waitForIntent("sync.openDM", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle { open.session.verifications.reads > readsBefore }
        let shownAfterClose = open.session.verifications.shown
        await open.close()

        // Assert
        #expect(shownAfterClose == nil)
        #expect(open.window.statistics.verificationSheets == 1)
    }

    /// Writes a request Alice's device sent this device, open for an hour, as the owner's ingest leaves it.
    static func placeRequest(in scene: AppScene, account: RegisteredAccount) async throws {
        let request = VerificationPhase.requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
        let flow = StoredFlow(
            identity: FlowIdentity(
                id: try FlowID("flow-from-alice"), transport: .toDevice, role: .responder, peerUser: AppScene.alice, peerDevice: try DeviceId("ALICEDEV"),
                pinned: nil),
            state: VerificationFlowState(phase: request, seen: []), expiresAt: ServerInstant(milliseconds: Int64(Date.now.timeIntervalSince1970 * 1_000) + 3_600_000),
            secrets: try FlowSecrets.generate())
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try VerificationFlowStore.save(flow, own: AppScene.me, in: &txn)
        }
    }
}
