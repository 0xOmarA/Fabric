internal import AppKit
internal import FabricE2EE
internal import FabricPresentation
internal import Foundation
internal import SwiftUI

/// The verification sheet (ES 1.8.11, EI 1.24): the screen of the flow's phase, the symbols or numbers to compare,
/// the QR code to show or the camera to scan with, and the buttons each phase allows. Every phase and every typed end
/// of a flow has its words; no screen has a button the phase would refuse. The buttons are C67's content buttons
/// (`FormButton`): the answer that cancels, refuses or chooses a method outlined, the one that goes forward green, each
/// with its hover and pressed look and the pointing hand, dimmed and still while an answer waits; none answers Return,
/// as none did.
///
/// ```swift
/// VerificationSheetView(model: sheet, cameras: parts.capture.qrCameras) { dismiss() }
/// ```
struct VerificationSheetView: View {
    /// The model whose state is shown.
    let model: VerificationSheetModel
    /// Where the scan view's camera comes from (`InterfaceParts.capture`).
    let cameras: any QRCodeCameras
    /// Closes the sheet.
    let close: () -> Void

    /// The sheet.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(VerificationCopy.title)
                .font(.title2)
            Text(VerificationCopy.text(of: model.state.step))
                .fixedSize(horizontal: false, vertical: true)
            if let notice = model.state.notice {
                NoticeRow(text: VerificationCopy.notice(notice))
            }
            if let waiting = model.waitingLine {
                Text(waiting)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            if case .failed = model.state.camera {
                NoticeRow(text: VerificationCopy.cameraProblem)
            }
            buttons
        }
        .padding(24)
        .frame(width: 440)
        .disabled(model.state.pending != nil)
    }

    /// What the step shows besides its sentence.
    @ViewBuilder private var content: some View {
        switch model.state.step {
        case .choosingMethod(let choices):
            if let code = choices.shownCode {
                QRCodeImage(bytes: code, label: VerificationCopy.qrLabel)
            }
            if model.state.camera == .scanning {
                CameraScanView(cameras: cameras, found: { model.scanned($0) }, failed: { model.cameraFailed($0) })
                    .frame(width: 280, height: 210)
            }
        case .comparing(let comparison):
            comparisonView(comparison)
        case .incomingRequest, .incomingRequestWithoutSupportedMethod, .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .peerScanned,
            .finishing, .finished:
            EmptyView()
        }
    }

    /// The symbols with their names, or the numbers.
    private func comparisonView(_ comparison: VerificationComparison) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if comparison.symbols.isEmpty {
                Text(comparison.numbers.map(String.init).joined(separator: "  "))
                    .font(Font(FabricFont.font(.sasNumber) as CTFont))
            } else {
                HStack(spacing: 10) {
                    ForEach(Array(comparison.symbols.enumerated()), id: \.offset) { _, symbol in
                        VStack {
                            Text(symbol.emoji)
                                .font(.largeTitle)
                            Text(symbol.name)
                                .font(.caption)
                        }
                    }
                }
            }
        }
    }

    /// The buttons the phase allows.
    @ViewBuilder private var buttons: some View {
        HStack {
            switch model.state.step {
            case .incomingRequest, .incomingRequestWithoutSupportedMethod:
                ForEach(Array(model.state.step.requestAnswers.enumerated()), id: \.offset) { index, answer in
                    if index > 0 {
                        Spacer()
                    }
                    button(VerificationCopy.label(of: answer), style: answer == .accept ? .green : .outlined, reach: .others) { model.perform(answer.action) }
                }
            case .choosingMethod(let choices):
                button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
                Spacer()
                if choices.canScan {
                    button(VerificationCopy.scan, style: .outlined) { model.openCamera() }
                }
                if choices.canCompare {
                    button(VerificationCopy.compare, style: .outlined, reach: .others) { model.perform(.startSas) }
                }
            case .comparing:
                button(VerificationCopy.mismatch, style: .outlined, reach: .others) { model.perform(.rejectSas) }
                Spacer()
                button(VerificationCopy.match, style: .green, reach: .others) { model.perform(.confirmSas) }
            case .peerScanned:
                button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
                Spacer()
                button(VerificationCopy.scanned, style: .green, reach: .others) { model.perform(.confirmQRScanned) }
            case .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .finishing:
                button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
                Spacer()
            case .finished(let result):
                finishedButtons(result)
            }
        }
    }

    /// The buttons of an ended flow: Done, and Try Again where this device's request to its own devices ended without
    /// verifying (cancelled there, timed out, failed), which asks them again. A flow that ended without some secrets
    /// offers no retry: the secrets were asked for and are kept whenever they come, and an ended flow never moves again.
    @ViewBuilder private func finishedButtons(_ result: VerificationResult) -> some View {
        Spacer()
        if let restart = model.restart, !result.verifiedThisDevice {
            button(VerificationCopy.retry, style: .outlined) { restart() }
        }
        button(VerificationCopy.done, style: .green) { close() }
    }

    /// A content button reading `title` in `style`, doing `action`; a new title is a new button, as AppKit's button is
    /// made with its title. `reach` says whom its press reaches: every answer the other side sees (Accept, Decline,
    /// Compare Emoji, They Match, They Don't Match, Yes, They Saw It, and Cancel, which they see as "cancelled") refuses a
    /// click that only brings Fabric forward; Scan Their Code, Try Again (this account's own devices) and Done take it.
    private func button(_ title: String, style: ContentButtonStyle, reach: FirstClickReach = .onlyHere, action: @escaping () -> Void) -> some View {
        VerificationButton(title: title, style: style, reach: reach, action: action)
            .fixedSize()
            .id(title)
    }
}

/// One of the verification sheet's buttons: a `FormButton` (C67) in SwiftUI, its hover through `PointerHover` and its
/// pointing hand through `PointerHand`, enabled as the sheet's environment says. It answers no key: the sheet never had a
/// default button, and Return must never confirm a comparison.
private struct VerificationButton: NSViewRepresentable {
    /// The title, which VoiceOver reads.
    let title: String
    /// The style.
    let style: ContentButtonStyle
    /// Whom its press reaches, which decides whether it acts on the first click.
    let reach: FirstClickReach
    /// What a press does.
    let action: () -> Void

    /// The button.
    func makeNSView(context: Context) -> FormButton {
        let button = FormButton(title: title, style: style)
        button.refusesFirstClick = reach == .others
        button.target = context.coordinator
        button.action = #selector(VerificationButtonTarget.pressed)
        return button
    }

    /// Follows the title's action and the sheet's enabled state.
    func updateNSView(_ button: FormButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = context.environment.isEnabled
    }

    /// The button's size.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FormButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    /// The target the button sends its press to.
    func makeCoordinator() -> VerificationButtonTarget {
        VerificationButtonTarget(action: action)
    }
}

/// Hands a verification button's press to its action.
@MainActor
private final class VerificationButtonTarget: NSObject {
    /// What a press does.
    var action: () -> Void

    /// A target doing `action`.
    init(action: @escaping () -> Void) {
        self.action = action
    }

    /// The button was pressed.
    @objc func pressed() {
        action()
    }
}
