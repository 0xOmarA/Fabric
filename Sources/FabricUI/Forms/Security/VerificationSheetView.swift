internal import FabricE2EE
internal import Foundation
internal import SwiftUI

/// The verification sheet (ES 1.8.11, EI 1.24): the screen of the flow's phase, the symbols or numbers to compare,
/// the QR code to show or the camera to scan with, and the buttons each phase allows. Every phase and every typed end
/// of a flow has its words; no screen has a button the phase would refuse.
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
    /// Whether the camera is open.
    @State private var scanning = false
    /// Why the camera cannot be used, when it cannot.
    @State private var cameraProblem: CameraScanFailure?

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
            content
            if cameraProblem != nil {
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
            if scanning {
                CameraScanView(cameras: cameras, found: { bytes in
                    scanning = false
                    model.perform(.scanQR(bytes))
                }, failed: { problem in
                    scanning = false
                    cameraProblem = problem
                })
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
                    button(VerificationCopy.label(of: answer)) { model.perform(answer.action) }
                }
            case .choosingMethod(let choices):
                button(VerificationCopy.cancel) { model.perform(.cancel) }
                Spacer()
                if choices.canScan {
                    button(VerificationCopy.scan) { scanning = true }
                }
                if choices.canCompare {
                    button(VerificationCopy.compare) { model.perform(.startSas) }
                }
            case .comparing:
                button(VerificationCopy.mismatch) { model.perform(.rejectSas) }
                Spacer()
                button(VerificationCopy.match) { model.perform(.confirmSas) }
            case .peerScanned:
                button(VerificationCopy.cancel) { model.perform(.cancel) }
                Spacer()
                button(VerificationCopy.scanned) { model.perform(.confirmQRScanned) }
            case .waitingForPeer, .negotiating, .waitingForPeerToConfirm, .finishing:
                button(VerificationCopy.cancel) { model.perform(.cancel) }
                Spacer()
            case .finished(let result):
                finishedButtons(result)
            }
        }
    }

    /// The buttons of an ended flow.
    @ViewBuilder private func finishedButtons(_ result: VerificationResult) -> some View {
        Spacer()
        if case .verifiedWithoutSecrets = result {
            button(VerificationCopy.retry) { model.perform(.retrySecretTransfer) }
        }
        button(VerificationCopy.done) { close() }
    }

    /// A button with a text label.
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(title)
        }
    }
}
