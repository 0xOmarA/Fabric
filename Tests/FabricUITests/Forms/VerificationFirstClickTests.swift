import AppKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricTestTime
import Testing

@testable import FabricUI

/// A first click on the verification sheet while Fabric is not the active app only brings the window forward for every
/// button whose press the other side sees: Accept and Decline of a request, Compare Emoji, They Match, They Don't Match,
/// Yes, They Saw It, and Cancel (they see the verification cancelled) in each step that offers it. Each button is a
/// `FormButton` in the sheet's real hosting controller, in a sheet window laid out as the app shows it, clicked as AppKit
/// decides a click on a window that is not key (`InactiveWindowClick`). Done, which only closes the sheet, takes the first
/// click and closes it, so the same path shows a click that is delivered.
@MainActor
struct VerificationFirstClickTests {
    /// For each step, the buttons whose press reaches the other side: the first click on each only brings the window
    /// forward and the gateway records no action; the second click acts. Done takes the first click.
    @Test func buttonsThatAnswerTheOtherSideRefuseTheFirstClick() async throws {
        // Arrange
        let steps: [(String, VerificationPhase, [String])] = [
            ("request", Self.requested, [VerificationCopy.accept, VerificationCopy.decline]),
            ("choosing", Self.ready, [VerificationCopy.compare, VerificationCopy.cancel]),
            ("comparing", SheetPointerTests.comparing, [VerificationCopy.match, VerificationCopy.mismatch]),
            ("scanned", Self.exchanging, [VerificationCopy.scanned, VerificationCopy.cancel]),
            ("waiting", Self.waiting, [VerificationCopy.cancel]),
        ]
        var firsts: [String: (refused: Bool, actions: Int)] = [:]
        var seconds: [String: Int] = [:]

        // Act
        for (step, phase, titles) in steps {
            for title in titles {
                let name = "\(step): \(title)"
                let gateway = ScriptedVerificationGateway { .accepted }
                let model = Self.model(phase, gateway: gateway)
                let (window, buttons) = Self.sheet(model) {}
                let button = try #require(buttons.first { $0.title == title }, "\(name) in \(buttons.map(\.title))")
                let first = InactiveWindowClick.first(name, on: button)
                await model.settled()
                firsts[name] = (first.refused, gateway.actions.count)
                InactiveWindowClick.second(name, on: button)
                await model.settled()
                seconds[name] = gateway.actions.count
                window.close()
            }
        }
        var closed = 0
        let (doneWindow, doneButtons) = Self.sheet(Self.model(.done(.timedOut), gateway: ScriptedVerificationGateway { .accepted })) { closed += 1 }
        let done = InactiveWindowClick.first("Done", on: try #require(doneButtons.first { $0.title == VerificationCopy.done }))
        doneWindow.close()

        // Assert
        #expect(firsts.count == 9)
        for (name, first) in firsts {
            #expect(first.refused && first.actions == 0, "\(name): \(first)")
            #expect(seconds[name] == 1, "\(name): the second click recorded \(seconds[name] ?? 0) actions")
        }
        #expect(done.acted && closed == 1, "\(done)")
    }

    // MARK: Support

    /// A sheet model at `phase` recording through `gateway`.
    static func model(_ phase: VerificationPhase, gateway: ScriptedVerificationGateway) -> VerificationSheetModel {
        VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: try! FlowID("flow-1"), phase: phase), gateway: gateway, languages: ["en"], time: ManualTimeSource().timeSource)
    }

    /// A request the other side sent.
    static var requested: VerificationPhase {
        .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
    }

    /// A request this device sent, waiting for the other side.
    static var waiting: VerificationPhase {
        .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [], targets: [], origin: .sentByUs, buffered: []))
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
}
