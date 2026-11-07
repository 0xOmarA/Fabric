import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Testing

/// The window's verification sheets composed over the production composition (ES 1.8.11, EI 1.24): a request the store
/// holds opens the window's sheet once, at its request step, and a sheet the user closed is not shown again when the
/// account's feed brings the next read of the flows. What the sheet does with the user's answer is
/// `VerificationSheetFlowTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VerificationCompositionTests {
    /// The store holds an incoming request: the window shows its sheet once, at the request step. Once the user closed
    /// it, the next read of the flows (the commit of the owner's next import) leaves the window with no sheet, the
    /// sheet still shown only that once.
    @Test func incomingRequestOpensTheWindowsSheetOnceAndAClosedSheetStaysClosedAfterTheNextRead() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await Self.placeRequest(in: scene, account: account)
        }
        await open.waitUntilOwned()
        await open.scene.settle { open.window.verificationSheet.model != nil }
        let model = try #require(open.window.verificationSheet.model)
        let firstStep = model.state.step
        let verifications = open.session.verifications

        // Act
        verifications.closed(model)
        let readsBefore = verifications.reads
        try await open.untilEveryRecordedCommandIsImported()
        await open.scene.settle { verifications.reads > readsBefore }
        let rest = await open.scene.rest()
        let shownAfterClose = verifications.shown
        let sheets = open.window.statistics.verificationSheets
        await open.close()

        // Assert
        #expect(firstStep == .incomingRequest)
        #expect(rest == .resting)
        #expect(shownAfterClose == nil)
        #expect(sheets == 1)
    }

    /// Writes a request Alice's device sent this device, its prompt open until 2100, as the owner's ingest leaves it.
    static func placeRequest(in scene: AppScene, account: RegisteredAccount) async throws {
        let request = VerificationPhase.requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
        let flow = StoredFlow(
            identity: FlowIdentity(
                id: try FlowID("flow-from-alice"), transport: .toDevice, role: .responder, peerUser: AppScene.alice, peerDevice: try DeviceId("ALICEDEV"),
                pinned: nil),
            state: VerificationFlowState(phase: request, seen: []), startedAt: ServerInstant(milliseconds: 0), expiresAt: ServerInstant(milliseconds: 4_102_444_800_000),
            secrets: try FlowSecrets.generate())
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try VerificationFlowStore.save(flow, own: AppScene.me, in: &txn)
        }
    }
}
