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
/// with its hover and pressed look and the pointing hand. The title keeps Cancel reachable while a command is pending.
///
/// ```swift
/// VerificationSheetView(model: sheet, cameras: parts.capture.qrCameras) { dismiss() }
/// ```
struct VerificationSheetView: View {
    /// The model whose state is shown.
    let model: VerificationSheetModel
    /// Where the scan view's camera comes from (`InterfaceParts.capture`).
    let cameras: any QRCodeCameras
    var textSize: CGFloat = TranscriptScale.standard.bodyPointSize
    /// Supplies the account's person pictures.
    let avatars: (any RoomAvatarImages)?
    /// Enriches the flow's typed identity with a name and picture.
    let resolve: (@MainActor @Sendable (VerificationPeer) async -> VerificationSubject)?
    /// Dismisses the sheet and cancels an open flow.
    let close: () -> Void

    /// The selected comparison display. The flow is the same for either method.
    @State private var method: VerificationDisplayMethod = .emoji

    /// The appearance's role values, shared with the other form sheets.
    @Environment(\.fabricContrast) private var contrast

    /// The fitted sheet identifies the peer even while an action is pending.
    var body: some View {
        FormSheet(model.title, size: .verification, closeLabel: closeLabel, close: close) {
            VerificationContent {
                if let subject = model.state.subject {
                    subjectRow(subject)
                }
            } instruction: {
                instructions
            } phase: {
                content.disabled(model.state.pending != nil)
            }
        } footer: {
            Group { buttons }
                .disabled(model.state.pending != nil)
        }
        .task(id: model.state.subject?.peer) {
            if let peer = model.state.subject?.peer, let resolve {
                model.resolveSubject(await resolve(peer))
            }
        }
    }

    /// The waiting phases show a progress sign beside the current instruction.
    @ViewBuilder private var instructions: some View {
        if let waiting = model.waitingLine {
            progress(waiting)
        } else if waitsForPeer {
            progress(sentence)
        } else if case .finished(let result) = model.state.step {
            ended(result)
        } else {
            instruction(sentence)
        }
        if let notice = model.state.notice {
            NoticeRow(text: VerificationCopy.notice(notice))
        }
        if model.showsCameraProblem {
            NoticeRow(text: VerificationCopy.cameraProblem)
        }
    }

    /// Uses the same status mark and measure as other forms.
    private func progress(_ sentence: String) -> some View {
        FormFeedbackLine(.progress) {
            SlackSpinner(side: FormFeedbackStyle.progressSide)
        } words: {
            instruction(sentence)
        } action: {
            EmptyView()
        }
    }

    /// An ended flow's sentence after its mark (C-39): a completed check, one still waiting for keys and one that did not
    /// verify each look different, never like a step still in progress.
    private func ended(_ result: VerificationResult) -> some View {
        let mark = Self.endMark(of: result)
        return FormFeedbackLine(.progress) {
            FormFeedbackLine<EmptyView, EmptyView, EmptyView>.warningGlyph(
                FabricSymbol.image(SymbolUse(mark.symbol, FormFeedbackStyle.progressSide)), tint: colour(mark.ink))
        } words: {
            instruction(sentence)
        } action: {
            EmptyView()
        }
    }

    /// The mark of an ended flow: a green tick once verified, a clock while the verified device's keys are still to
    /// come, a red exclamation mark when the check was cancelled, timed out or failed.
    static func endMark(of result: VerificationResult) -> (symbol: SymbolName, ink: ColourRole) {
        switch result {
        case .verified: (.checkmarkCircleFill, .primaryGreen)
        case .verifiedWithoutSecrets: (.clockArrowCirclepath, .metaText)
        case .cancelled, .timedOut, .failed: (.exclamationmarkCircle, .inputError)
        }
    }

    /// Gives the instructions the verification body's type and ink.
    private func instruction(_ line: String) -> some View {
        PrefsText(line, role: .verificationInstruction, colour: .fixed(.metaText))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Pending protocol phases keep the title row available for Cancel.
    private var waitsForPeer: Bool {
        switch model.state.step {
        case .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .finishing: true
        default: false
        }
    }

    /// Describes the method the user can see on this step.
    private var sentence: String {
        VerificationCopy.instruction(of: model.state.step, subject: model.state.subject, camera: model.state.camera, showsNumbers: method == .numbers)
    }

    /// The title action cancels an open flow, and simply closes its settled result.
    private var closeLabel: String {
        if case .finished = model.state.step { return "Close" }
        return VerificationCopy.cancel
    }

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
                VerificationContentMetrics.deviceGlyph(
                    FabricSymbol.image(SymbolUse(symbol, VerificationContentMetrics.deviceGlyphSide, .regular)), ink: colour(.bodyText))
            }
        }
    }

    /// What the step shows besides its sentence.
    @ViewBuilder private var content: some View {
        switch model.state.step {
        case .choosingMethod(let choices):
            if model.state.camera == .scanning {
                CameraScanView(cameras: cameras, found: { model.scanned($0) }, failed: { model.cameraFailed($0) })
            } else if let code = choices.shownCode {
                FabricComponents.QRCodeImage(bytes: code, label: VerificationCopy.qrLabel, edge: colour(.hairline))
                    .frame(maxWidth: .infinity)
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
        let base = FabricFont.font(.sasEmojiName)
        let caption = NSFont(descriptor: base.fontDescriptor, size: base.pointSize * textSize / TranscriptScale.standard.bodyPointSize) ?? base
        let longest = comparison.symbols.map { ceil(($0.name as NSString).size(withAttributes: [.font: caption]).width) }.max() ?? 0
        return VerificationComparisonCard(
            symbols: comparison.symbols.map { VerificationCodeSymbol($0.emoji, name: $0.name) },
            numbers: comparison.numbers, method: $method,
            fill: colour(.codeBlockFill), edge: colour(.codeBlockEdge), meta: colour(.metaText),
            caption: Font(caption as CTFont), columnWidth: max(64, longest + 2), digits: Font(FabricFont.font(.sasNumber) as CTFont))
    }

    /// The buttons the phase allows.
    @ViewBuilder private var buttons: some View {
        switch model.state.step {
        case .incomingRequest, .incomingRequestWithoutSupportedMethod:
            let answers = model.state.step.requestAnswers
            ForEach(answers.indices, id: \.self) { index in
                let answer = answers[index]
                button(VerificationCopy.label(of: answer), style: answer == .accept ? .green : .outlined, reach: .others) { model.perform(answer.action) }
            }
        case .choosingMethod(let choices):
            button(VerificationCopy.cancel, style: .outlined, reach: .others) { model.perform(.cancel) }
            if choices.canScan {
                button(VerificationCopy.scan, style: .outlined) { model.openCamera() }
            }
            if choices.canCompare {
                button(VerificationCopy.compare, style: .green, reach: .others) { model.perform(.startSas) }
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

    /// The buttons of an ended flow: Done, and Try Again when a request with a known counterpart ended without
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
        NativeFormAction(makeButton: {
            let button = FormButton(title: title, style: style)
            button.refusesFirstClick = reach == .others
            return button
        }, action: action)
        .fixedSize()
        .id(title)
    }
}
