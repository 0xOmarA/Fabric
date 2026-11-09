import AppKit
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

    /// Scan Their Code in the window's sheet of a ready flow whose other device shows a code opens the scan view on the
    /// window's verification camera (`InterfaceParts.capture`, the scene's scripted camera): exactly one scan starts,
    /// shown in the sheet, so no test opens the Mac's camera or reaches its device gate.
    @Test func scanInTheWindowsSheetStartsOneScanOnTheWindowsCamera() async throws {
        // Arrange
        let ready = VerificationPhase.ready(
            ReadyInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.qrCodeShowV1, .reciprocateV1], shownCode: nil))
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await Self.placeFlow(in: scene, account: account, phase: ready, role: .initiator)
        }
        await open.waitUntilOwned()
        await open.scene.settle {
            guard case .choosingMethod(let choices) = open.window.verificationSheet.model?.state.step else {
                return false
            }
            return choices.canScan
        }
        guard case .shown(_, let sheet, _) = open.window.verificationSheet, let host = sheet.contentView else {
            Issue.record("no verification sheet: \(open.window.verificationSheet)")
            await open.close()
            return
        }
        host.setFrameSize(host.fittingSize)
        sheet.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let cameras = open.scene.capture.qrCameras
        let before = cameras.scans.count

        // Act
        let refusal = SheetButtons.press(VerificationCopy.scan, in: host)
        _ = await open.scene.rest()
        host.layoutSubtreeIfNeeded()
        let scans = cameras.scans
        let shownInSheet = scans.map { $0.view.isDescendant(of: host) }
        await open.close()

        // Assert
        #expect(before == 0)
        #expect(refusal == nil)
        #expect(scans.count == 1)
        #expect(shownInSheet == [true])
    }

    /// Writes a request Alice's device sent this device, its prompt open until 2100, as the owner's ingest leaves it.
    static func placeRequest(in scene: AppScene, account: RegisteredAccount) async throws {
        let request = VerificationPhase.requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
        try await placeFlow(in: scene, account: account, phase: request, role: .responder)
    }

    /// Writes a flow with Alice's device in `phase`, this device its `role`, open until 2100, as the owner's ingest
    /// leaves it.
    static func placeFlow(in scene: AppScene, account: RegisteredAccount, phase: VerificationPhase, role: FlowRole) async throws {
        let flow = StoredFlow(
            identity: FlowIdentity(
                id: try FlowID("flow-from-alice"), transport: .toDevice, role: role, peerUser: AppScene.alice, peerDevice: try DeviceId("ALICEDEV"),
                pinned: nil),
            state: VerificationFlowState(phase: phase, seen: []), startedAt: ServerInstant(milliseconds: 0), expiresAt: ServerInstant(milliseconds: 4_102_444_800_000),
            secrets: try FlowSecrets.generate())
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try VerificationFlowStore.save(flow, own: AppScene.me, in: &txn)
        }
    }
}

/// The buttons of a hosted sheet, pressed as the user presses them: an AppKit button by its click, any other control
/// through its accessibility press, the action VoiceOver performs.
@MainActor
enum SheetButtons {
    /// Presses the first button under `root` named `title` (its title, accessibility label or value, or the text it
    /// holds): nil once pressed, otherwise what `root` holds, for the failure.
    static func press(_ title: String, in root: NSView) -> String? {
        let views = descendants(of: root)
        if let button = views.compactMap({ $0 as? NSButton }).first(where: { names($0).contains(title) }) {
            button.performClick(nil)
            return nil
        }
        var seen: [String] = []
        if let element = button(named: title, under: root.accessibilityChildren() ?? [], seen: &seen) {
            return element.accessibilityPerformPress() ? nil : "the button \(title) refused the press"
        }
        return "no button \(title); views \(views.map { String(describing: type(of: $0)) }), accessibility \(seen)"
    }

    /// Every view under `root`, depth first.
    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// What `element` is called: its title, accessibility label and title, and its value when that is text.
    private static func names(_ element: any NSAccessibilityProtocol) -> [String] {
        var names = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityValue() as? String].compactMap { $0 }
        if let button = element as? NSButton {
            names.append(button.title)
        }
        return names
    }

    /// The first button among `children` and their children, depth first, named `title` itself or by the text it holds;
    /// `seen` gets each element's role and names.
    private static func button(named title: String, under children: [Any], seen: inout [String]) -> (any NSAccessibilityProtocol)? {
        for child in children {
            guard let element = child as? any NSAccessibilityProtocol else {
                continue
            }
            let held = element.accessibilityChildren() ?? []
            seen.append("\(element.accessibilityRole()?.rawValue ?? "?") \(names(element))")
            if element.accessibilityRole() == .button, names(element).contains(title) || texts(under: held).contains(title) {
                return element
            }
            if let found = button(named: title, under: held, seen: &seen) {
                return found
            }
        }
        return nil
    }

    /// The names of every element under `children`.
    private static func texts(under children: [Any]) -> [String] {
        children.compactMap { $0 as? any NSAccessibilityProtocol }.flatMap { names($0) + texts(under: $0.accessibilityChildren() ?? []) }
    }
}
