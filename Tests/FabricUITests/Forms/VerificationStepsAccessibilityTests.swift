import AppKit
import FabricCore
import FabricPresentation
import FabricCrypto
import FabricE2EE
import FabricPlatform
import FabricProtocol
import FabricTestTime
import Testing

@testable import FabricUI

/// The verification sheet's steps as an assistive client reads them (the audit's uncovered "verification sheet's own
/// steps"): the sheet is SwiftUI, which builds its accessibility tree only once a client is announced, so the test
/// announces one as VoiceOver does (`AXEnhancedUserInterface`) and walks each step with the requests AppKit hands a
/// client. Every step's controls read something, and every step reads its words.
@MainActor
@Suite(.serialized)
struct VerificationStepsAccessibilityTests {
    /// The flow of the scenarios.
    private static let flowID = try! FlowID("flow-1")

    /// The roles a person operates, as a client reads them.
    static let operated: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea", "AXSlider", "AXLink",
        "AXComboBox", "AXIncrementor", "AXDisclosureTriangle",
    ]

    /// Waiting for the other device, an incoming request, choosing a method, comparing emoji, and the two ends: each
    /// step is built for the client, reads at least one text, and has no control that reads as nothing.
    @Test func everyStepReadsItsWordsAndControls() async throws {
        // Arrange
        let point = try Curve25519PublicKey(validating: [9] + Array(repeating: 0, count: 31))
        let agreement = SasAgreement(side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji, .decimal], canonicalStart: [])
        let codes = SasCodes(emoji: SasEmojiCode(bytes: [0, 1, 2, 3, 4, 5]), decimals: SasDecimalCode(bytes: [1, 2, 3, 4, 5]))
        let request = { (origin: RequestOrigin) in
            VerificationPhase.requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: origin, buffered: []))
        }
        let phases: [(String, VerificationPhase)] = [
            ("waiting", request(.sentByUs)), ("incoming", request(.received(requestedAt: 0))),
            ("choosing", .ready(ReadyInfo(ourMethods: [.sasV1, .qrCodeScanV1], theirMethods: [.sasV1, .qrCodeShowV1], shownCode: nil))),
            ("comparing", .sasComparing(SasDisplay(agreement: agreement, theirKey: point, codes: codes, earlyMac: nil))),
            ("verified", .done(.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil)))),
            ("timed out", .done(.timedOut)),
        ]
        var findings: [String] = []
        var unbuilt: [String] = []
        var silent: [String] = []

        // Act
        AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }
        for (name, phase) in phases {
            let model = VerificationSheetModel(
                flow: VerificationFlowSnapshot(id: Self.flowID, phase: phase), gateway: ScriptedVerificationGateway { .accepted }, languages: ["en"],
                time: ManualTimeSource().timeSource)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentViewController = FormHosting.verification(model, cameras: NoQRCameras()) {}
            window.layoutIfNeeded()
            if !(await Self.treesBuilt(in: window)) {
                unbuilt.append(name)
            }
            let read = Self.read(window)
            findings += read.unread.map { "\(name): \($0)" }
            if read.texts == 0 {
                silent.append(name)
            }
            window.close()
        }

        // Assert
        #expect(unbuilt.isEmpty, "SwiftUI built no tree for \(unbuilt)")
        #expect(silent.isEmpty, "steps that read no words: \(silent)")
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
    }

    /// N28L-25: the camera's warning is read in the step it belongs to and not on the finished sheet. With the camera
    /// failed while the person chooses how to verify, the sheet reads the warning; once the check ends it reads
    /// "Verified." without it. Read from the window's accessibility tree, so a view that shows the warning whenever the
    /// camera failed fails here, which the model's own test (`theCameraProblemLeavesWithTheStepItBelongsTo`) cannot see.
    @Test func theFinishedSheetReadsNoCameraWarning() async throws {
        // Arrange
        let choosing = VerificationPhase.ready(ReadyInfo(ourMethods: [.sasV1, .qrCodeScanV1], theirMethods: [.sasV1, .qrCodeShowV1], shownCode: nil))
        let verified = VerificationPhase.done(.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil)))
        let model = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: Self.flowID, phase: choosing), gateway: ScriptedVerificationGateway { .accepted }, languages: ["en"],
            time: ManualTimeSource().timeSource)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = FormHosting.verification(model, cameras: NoQRCameras()) {}
        AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }

        // Act
        model.cameraFailed(.notAllowed)
        let whileChoosing = await Self.words(of: window, once: { $0.contains(VerificationCopy.cameraProblem) })
        model.update(VerificationFlowSnapshot(id: Self.flowID, phase: verified))
        let whenVerified = await Self.words(of: window, once: { $0.contains("Verified.") })
        window.close()

        // Assert
        #expect(whileChoosing.contains(VerificationCopy.cameraProblem), "\(whileChoosing)")
        #expect(whenVerified.contains("Verified."), "\(whenVerified)")
        #expect(!whenVerified.contains(VerificationCopy.cameraProblem), "\(whenVerified)")
    }

    /// The words `window` reads (its texts' values, titles and labels), once `shown` holds for them or after 200 turns
    /// of the main queue, the window laid out at each turn.
    static func words(of window: NSWindow, once shown: ([String]) -> Bool) async -> [String] {
        for _ in 0..<200 {
            window.contentView?.layoutSubtreeIfNeeded()
            if shown(texts(of: window)) {
                break
            }
            await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { resumed.resume() }
            }
        }
        return texts(of: window)
    }

    /// The values, titles and labels of the texts `window` reads now.
    static func texts(of window: NSWindow) -> [String] {
        guard let root = AccessibilityElement(window) else {
            return []
        }
        var texts: [String] = []
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            if element.role == "AXStaticText" {
                texts += [element.value, element.title, element.label].filter { !$0.isEmpty }
            }
            return true
        }
        return texts
    }

    /// A real pending sheet identifies its account and offers one live Cancel in its heading.
    @Test func pendingVerificationKeepsItsIdentityAndTitleCancel() async throws {
        // Arrange
        let user = try UserId("@lake:example.org")
        let subject = VerificationSubject(peer: .person(user), name: "Lake")
        let model = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: Self.flowID, phase: VerificationFirstClickTests.ready),
            gateway: ScriptedVerificationGateway { .accepted }, languages: ["en"], time: ManualTimeSource().timeSource,
            subject: subject)
        let controller = FormHosting.verification(model, cameras: NoQRCameras()) {}
        let window = SheetPointerTests.laidOut(SheetWindow(contentViewController: controller))
        defer { window.close() }

        // Act
        model.perform(.startSas)
        await model.settled()
        AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }
        let built = await Self.treesBuilt(in: window)
        let root = try #require(AccessibilityElement(window))
        var names: Set<String> = []
        var cancelCount = 0
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            let words = [element.title, element.label, element.value]
            names.formUnion(words)
            if element.role == "AXButton", element.enabled, words.contains(VerificationCopy.cancel) {
                cancelCount += 1
            }
            return true
        }

        // Assert
        #expect(built && model.state.pending != nil)
        #expect(root.title == "Verify Lake" || names.contains("Verify Lake"))
        #expect(names.contains(user.rawValue))
        #expect(cancelCount == 1)
    }

    /// A known own device supplies the quoted title and full device identifier; a stale lookup cannot name a new peer.
    @Test func ownDeviceIdentityFollowsTheCurrentPeer() throws {
        // Arrange
        let phone = try DeviceId("PHONE7")
        let laptop = try DeviceId("LAPTOP7")
        let model = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: Self.flowID, phase: VerificationFirstClickTests.ready),
            gateway: ScriptedVerificationGateway { .accepted }, languages: ["en"], time: ManualTimeSource().timeSource,
            subject: VerificationSubject(peer: .ownDevice(phone), name: "Work Phone"))
        let firstTitle = model.title
        let controller = FormHosting.verification(model, cameras: AbsentQRCodeCameras()) {}
        let window = SheetPointerTests.laidOut(SheetWindow(contentViewController: controller))
        defer { window.close() }

        // Act
        model.updateSubject(VerificationSubject(peer: .ownDevice(laptop)))
        model.resolveSubject(VerificationSubject(peer: .ownDevice(phone), name: "Work Phone"))
        let unresolved = model.title
        model.resolveSubject(VerificationSubject(peer: .ownDevice(laptop), name: "Travel Laptop", verifyingThisMac: true))
        let nativeTitle = window.title
        let accessibleTitle = window.accessibilityTitle()

        // Assert
        #expect(firstTitle == "Verify “Work Phone”")
        #expect(unresolved == "Verify Your Other Device")
        #expect(model.title == "Verify This Mac")
        #expect(nativeTitle == model.title && accessibleTitle == model.title)
        #expect(model.state.subject?.identifier == "LAPTOP7")
        #expect(model.state.subject?.displayName == "Travel Laptop")
    }

    /// Whether every SwiftUI hosting view of `window` built its tree within 200 turns of the main queue.
    static func treesBuilt(in window: NSWindow) async -> Bool {
        for _ in 0..<200 {
            if hostingViews(in: window.contentView).allSatisfy({ !(AccessibilityElement($0)?.declaredChildren.isEmpty ?? true) }) {
                return true
            }
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { resumed.resume() }
            }
        }
        return false
    }

    /// The SwiftUI hosting views below `view`, itself included.
    static func hostingViews(in view: NSView?) -> [NSView] {
        guard let view else {
            return []
        }
        return (view.className.contains("NSHostingView") ? [view] : []) + view.subviews.flatMap { hostingViews(in: $0) }
    }

    /// The controls of `window` a client reaches that read as nothing, and how many texts it reads.
    static func read(_ window: NSWindow) -> (unread: [String], texts: Int) {
        guard let root = AccessibilityElement(window) else {
            return (["no window element"], 0)
        }
        var unread: [String] = []
        var texts = 0
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            let spoken = [element.title, element.label, element.value, element.placeholder].contains { !$0.isEmpty }
            if element.role == "AXStaticText", spoken {
                texts += 1
            }
            let system = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(element.subrole)
                || AccessibilityAudit.isSystemPart(named: element.object.className)
            if operated.contains(element.role), !system, !spoken {
                unread.append("\(node.path) \(element.role) \(element.object.className)")
            }
            return true
        }
        return (unread, texts)
    }
}

/// A camera that never opens: no step walked here scans.
@MainActor
private final class NoQRCameras: QRCodeCameras {
    /// A scan that shows nothing.
    func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan {
        NoScan()
    }
}

/// A scan that was never started.
@MainActor
private final class NoScan: QRCodeScan {
    /// Nothing to stop.
    func stop() {}
}
