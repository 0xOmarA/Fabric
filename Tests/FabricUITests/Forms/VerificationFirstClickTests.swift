import AppKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

@testable import FabricUI

/// A first click on the verification sheet while Fabric is not the active app (the test host never is, and its sheet
/// window is never key) only brings the window forward for every button whose press the other person sees: Accept and
/// Decline of a request, Compare Emoji, They Match, They Don't Match and Yes, They Saw It. Each button is a `FormButton`
/// in the sheet's real hosting controller, in a sheet window laid out as the app shows it.
///
/// A real left mouse-down is made at the middle of each button for the window, the window's own hit test finds the view
/// under it, and the click is handed on only as AppKit hands a first click on an inactive window: to a view that answers
/// `acceptsFirstMouse(for:)` with true, which then completes the press as the mouse-up inside it does. The event is not
/// dispatched through `NSWindow.sendEvent` or the application object: a click AppKit delivers to a button runs its mouse
/// tracking loop, which does not return in a test, and a click on an inactive window may activate the test host on the
/// owner's screen. Done, which only closes the sheet, takes the first click and closes it, so the same path shows a
/// click that is handed on.
@MainActor
struct VerificationFirstClickTests {
    /// For each step, the buttons whose press reaches the other person: the first click on each hands nothing on and the
    /// gateway records no action. Done takes it and closes the sheet.
    @Test func buttonsThatAnswerTheOtherPersonRefuseTheFirstClick() async throws {
        // Arrange
        let steps: [(VerificationPhase, [String])] = [
            (Self.requested, [VerificationCopy.accept, VerificationCopy.decline]),
            (Self.ready, [VerificationCopy.compare]),
            (SheetPointerTests.comparing, [VerificationCopy.match, VerificationCopy.mismatch]),
            (Self.exchanging, [VerificationCopy.scanned]),
        ]
        var answers: [String: (click: FirstClickOutcome, actions: [VerificationAction])] = [:]
        var inactive = true

        // Act
        for (phase, titles) in steps {
            for title in titles {
                let gateway = ScriptedVerificationGateway { .accepted }
                let model = VerificationSheetModel(
                    flow: VerificationFlowSnapshot(id: try FlowID("flow-1"), phase: phase), gateway: gateway, languages: ["en"],
                    time: ManualTimeSource().timeSource)
                let (window, buttons) = Self.sheet(model) {}
                let button = try #require(buttons.first { $0.title == title }, "\(title) in \(buttons.map(\.title))")
                let handedOn = Self.firstClick(on: button, in: window)
                await model.settled()
                answers[title] = (handedOn, gateway.actions)
                inactive = inactive && !window.isKeyWindow && !NSApp.isActive
                window.close()
            }
        }
        var closed = 0
        let doneModel = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: try FlowID("flow-1"), phase: .done(.timedOut)), gateway: ScriptedVerificationGateway { .accepted },
            languages: ["en"], time: ManualTimeSource().timeSource)
        let (doneWindow, doneButtons) = Self.sheet(doneModel) { closed += 1 }
        let done = try #require(doneButtons.first { $0.title == VerificationCopy.done })
        let doneHandedOn = Self.firstClick(on: done, in: doneWindow)
        doneWindow.close()

        // Assert
        #expect(inactive)
        #expect(answers.count == 6)
        for (title, answer) in answers {
            #expect(answer.click == .refused && answer.actions.isEmpty, "\(title): \(answer)")
        }
        #expect(doneHandedOn == .handedOn && closed == 1)
    }

    // MARK: Support

    /// A request the other side sent.
    static var requested: VerificationPhase {
        .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
    }

    /// A ready flow whose method is to choose: emoji to compare.
    static var ready: VerificationPhase {
        .ready(ReadyInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], shownCode: nil))
    }

    /// The other device scanned this one's code and waits for the user to say it did.
    static var exchanging: VerificationPhase {
        let shown = try! VerificationQRCode(
            mode: .selfVerifyingTrustedMaster, flowId: "flow-1", firstKey: QRCodeKey(validating: Array(repeating: 1, count: 32)),
            secondKey: QRCodeKey(validating: Array(repeating: 2, count: 32)), sharedSecret: QRSharedSecret(validating: Array(repeating: 3, count: 16)))
        return .qrExchanging(QRExchange(shownCode: shown))
    }

    /// The sheet of `model` in a sheet window laid out as the app shows it, never shown, and its form buttons.
    static func sheet(_ model: VerificationSheetModel, close: @escaping () -> Void) -> (NSWindow, [FormButton]) {
        let controller = FormHosting.verification(model, cameras: AbsentQRCodeCameras(), close: close)
        let window = SheetPointerTests.laidOut(SheetWindow(contentViewController: controller))
        let buttons = SheetPointerTests.descendants(of: controller.view).compactMap { $0 as? FormButton }
        return (window, buttons)
    }

    /// What became of a first click.
    enum FirstClickOutcome: Equatable {
        /// The window's hit test found another view at the button's middle.
        case missed
        /// The button was hit and refused the first click: it only brings the window forward.
        case refused
        /// The button was hit, took the first click and completed the press.
        case handedOn
    }

    /// A first left mouse-down at the middle of `button` on the inactive `window`, handed on as AppKit hands it: only to
    /// the hit view that takes the first click, which then completes the press.
    static func firstClick(on button: FormButton, in window: NSWindow) -> FirstClickOutcome {
        let point = SheetPointerTests.middle(of: button)
        guard
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1),
            case .view(let hit) = button.windowHit(at: point), hit === button
        else {
            return .missed
        }
        guard hit.acceptsFirstMouse(for: event) else {
            return .refused
        }
        button.performClick(nil)
        return .handedOn
    }
}
