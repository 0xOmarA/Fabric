internal import AppKit
internal import FabricComponents
internal import FabricE2EE
internal import FabricPresentation
internal import Foundation
internal import SwiftUI

/// The verification sheet (ES 1.8.11, EI 1.24): the screen of the flow's phase, the symbols or numbers to compare,
/// the QR code to show or the camera to scan with, and the buttons each phase allows. Every phase and every typed end
/// of a flow has its words; no screen has a button the phase would refuse. The buttons are C67's content buttons
/// (`FormButton`): the answer that cancels, refuses or chooses a method outlined, the one that goes forward green, each
/// with its hover and pressed look and the pointing hand. While an answer waits, only the title's Cancel remains.
///
/// ```swift
/// VerificationSheetView(model: sheet, cameras: parts.capture.qrCameras) { dismiss() }
/// ```
struct VerificationSheetView: View {
    /// The model whose state is shown.
    let model: VerificationSheetModel
    /// Where the scan view's camera comes from (`InterfaceParts.capture`).
    let cameras: any QRCodeCameras
    /// Supplies the account's person pictures.
    let avatars: (any RoomAvatarImages)?
    /// Enriches the flow's typed identity with a name and picture.
    let resolve: (@MainActor @Sendable (VerificationPeer) async -> VerificationSubject)?
    /// Dismisses the sheet and cancels an open flow.
    let close: () -> Void

    /// The appearance's role values, shared with the other form sheets.
    @Environment(\.fabricContrast) private var contrast

    /// The fitted sheet identifies the peer even while an action is pending.
    var body: some View {
        FormSheet(model.title, size: .verification, closeLabel: closeLabel, close: close) {
            VStack(alignment: .leading, spacing: SheetShellMetrics.verificationSubjectGap) {
                if let subject = model.state.subject {
                    subjectRow(subject)
                }
                VStack(alignment: .leading, spacing: SheetShellMetrics.verificationContentGap) {
                    statusLine
                    if let notice = model.state.notice {
                        NoticeRow(text: VerificationCopy.notice(notice))
                    }
                    content
                    if case .failed = model.state.camera {
                        NoticeRow(text: VerificationCopy.cameraProblem)
                    }
                }
            }
        } footer: {
            if !busy {
                buttons
            }
        }
        .task(id: model.state.subject?.peer) {
            if let peer = model.state.subject?.peer, let resolve {
                model.resolveSubject(await resolve(peer))
            }
        }
    }

    /// The title action cancels an open flow, and simply closes its settled result.
    private var closeLabel: String {
        if case .finished = model.state.step { return "Close" }
        return VerificationCopy.cancel
    }

    /// A single, reachable Cancel in the title while the sheet waits.
    private var busy: Bool { model.state.isBusy }

    /// The peer's known name and its full Matrix account or device identifier.
    private func subjectRow(_ subject: VerificationSubject) -> some View {
        VerificationSubjectRow {
            subjectPicture(subject)
        } name: {
            PrefsText(subject.displayName, role: .prefsLabel, colour: .fixed(.bodyText))
        } identifier: {
            if let identifier = subject.identifier {
                PrefsText(identifier, role: .prefsCaption, colour: .fixed(.metaText))
                    .textSelection(.enabled)
            }
        }
    }

    /// Uses the same account portrait as the rest of the window; an own device takes its own neutral symbol.
    @ViewBuilder private func subjectPicture(_ subject: VerificationSubject) -> some View {
        let size = PersonPictureSize.avatar(VerificationContentMetrics.pictureSide)
        switch subject.peer {
        case .person(let user):
            if let avatars {
                PersonPictureHost(person: PersonPictureInput(user: user, photo: subject.photo), from: avatars, size: size, accessibility: .decorative)
            } else {
                PersonPictureHost(.generated(user), size: size)
            }
        case .ownDevice:
            VerificationDeviceTile(fill: colour(.glyphTileFill)) {
                let symbol = DeviceGlyph(name: subject.name).symbolName
                Image(nsImage: FabricSymbol.image(SymbolUse(symbol, 17, .regular)) ?? NSImage())
                    .renderingMode(.template)
                    .foregroundStyle(colour(.bodyText))
            }
        }
    }

    /// The sentence switches with the code destination; a pending action shows the same progress as a remote wait.
    private var statusLine: some View {
        VerificationStatusLine(busy: busy) {
            SlackSpinner(side: VerificationContentMetrics.indicatorSide)
        } sentence: {
            if let waiting = model.waitingLine {
                instruction(waiting)
            } else {
                instruction(stepSentence)
            }
        }
    }

    /// Fourteen-point meta ink for the step and its QR instructions.
    private func instruction(_ text: String) -> some View {
        Text(text)
            .font(Font(FabricFont.font(size: 14, weight: .regular, design: .standard) as CTFont))
            .foregroundStyle(colour(.metaText))
    }

    /// The directions identify which screen must display the code.
    private var stepSentence: String {
        if case .choosingMethod(let choices) = model.state.step {
            if model.state.camera == .scanning {
                return VerificationCopy.scanInstruction(for: model.state.subject)
            }
            if choices.shownCode != nil {
                return VerificationCopy.showInstruction(for: model.state.subject)
            }
        }
        return VerificationCopy.text(of: model.state.step, subject: model.state.subject)
    }

    /// What the step shows besides its sentence.
    @ViewBuilder private var content: some View {
        switch model.state.step {
        case .choosingMethod(let choices):
            if model.state.camera == .scanning {
                VerificationQRPlacement(.camera, edge: colour(.hairline)) {
                    CameraScanView(cameras: cameras, found: { model.scanned($0) }, failed: { model.cameraFailed($0) })
                }
            } else if let code = choices.shownCode {
                VerificationQRPlacement(.code, edge: colour(.hairline)) {
                    if let image = QRCodeImage.image(for: Data(code)) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .accessibilityLabel(VerificationCopy.qrLabel)
                    } else {
                        Text(VerificationCopy.qrLabel)
                    }
                }
            }
        case .comparing(let comparison):
            comparisonView(comparison)
        case .incomingRequest, .incomingRequestWithoutSupportedMethod, .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .peerScanned,
            .finishing, .finished:
            EmptyView()
        }
    }

    /// Resolves a design role for the containing sheet's appearance and contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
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
        switch model.state.step {
        case .incomingRequest, .incomingRequestWithoutSupportedMethod:
            ForEach(Array(model.state.step.requestAnswers.enumerated()), id: \.offset) { _, answer in
                button(VerificationCopy.label(of: answer), style: answer == .accept ? .green : .outlined, reach: .others) { model.perform(answer.action) }
            }
        case .choosingMethod(let choices):
            button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
            if choices.canScan {
                button(VerificationCopy.scan, style: .outlined) { model.openCamera() }
            }
            if choices.canCompare {
                button(VerificationCopy.compare, style: .outlined, reach: .others) { model.perform(.startSas) }
            }
        case .comparing:
            button(VerificationCopy.mismatch, style: .outlined, reach: .others) { model.perform(.rejectSas) }
            button(VerificationCopy.match, style: .green, reach: .others) { model.perform(.confirmSas) }
        case .peerScanned:
            button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
            button(VerificationCopy.scanned, style: .green, reach: .others) { model.perform(.confirmQRScanned) }
        case .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .finishing:
            EmptyView()
        case .finished(let result):
            finishedButtons(result)
        }
    }

    /// The buttons of an ended flow: Done, and Try Again where this device's request to its own devices ended without
    /// verifying (cancelled there, timed out, failed), which asks them again. A flow that ended without some secrets
    /// offers no retry: the secrets were asked for and are kept whenever they come, and an ended flow never moves again.
    @ViewBuilder private func finishedButtons(_ result: VerificationResult) -> some View {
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
