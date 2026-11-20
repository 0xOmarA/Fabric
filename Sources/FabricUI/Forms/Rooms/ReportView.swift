internal import FabricComponents
internal import FabricPresentation
internal import SwiftUI

/// The report form (ES 1.8.1) in Slack's dialog (`FormSheet`, C67, 460 pt): the title "Report" with the close ×, an honest
/// sentence about what a report does in `prefsDescription`, the optional reason in Slack's text area
/// (`PrefsTextArea`), then Cancel and Send Report in Slack's buttons; while it sends, Slack's spinner with "Sending your
/// report…" and the sentence that it cannot be taken back once sent and that closing the window does not stop it, with
/// no button that claims to; then the result. When the server has not answered in time the form says the report is
/// still on its way and offers Close and Don't Send, which takes it back only while nothing of it has left this Mac and
/// says which happened. Never the system's title font, secondary text, bezelled field or push buttons.
///
/// ```swift
/// ReportView(model: model) { dismiss() }
/// ```
struct ReportView: View {
    /// The model whose state is shown.
    let model: ReportModel
    /// Closes the sheet.
    let close: () -> Void
    /// The reason field.
    @State private var reason = ""

    /// The reason's fewest and most lines.
    static let reasonLines = 3...6

    /// One page per state.
    var body: some View {
        FormSheet(RoomCopy.reportTitle, size: .report, close: close) {
            switch model.state {
            case .editing(let problem, let failure):
                PrefsText(RoomCopy.reportNote, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                PrefsTextArea(RoomCopy.reasonField, text: $reason, lines: Self.reasonLines.lowerBound, maxLines: Self.reasonLines.upperBound)
                if let problem {
                    PrefsErrorLine(RoomCopy.problem(problem))
                }
                if let failure {
                    PrefsErrorLine(RoomAdminCopy.failure(failure))
                }
            case .sending:
                HStack(spacing: 8) {
                    SlackSpinner()
                    PrefsText(RoomCopy.reportSending, role: .prefsBody, colour: .fixed(.bodyText))
                }
                PrefsText(RoomCopy.reportCannotBeStopped, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            case .sent:
                PrefsText(RoomCopy.reported, role: .prefsBody, colour: .fixed(.bodyText))
            case .waiting(let withdrawFailed):
                PrefsText(RoomCopy.reportWaiting, role: .prefsBody, colour: .fixed(.bodyText))
                if withdrawFailed {
                    PrefsErrorLine(RoomCopy.reportNotTakenBack)
                }
            case .withdrawing:
                HStack(spacing: 8) {
                    SlackSpinner()
                    PrefsText(RoomCopy.reportTakingBack, role: .prefsBody, colour: .fixed(.bodyText))
                }
            case .withdrawn:
                PrefsText(RoomCopy.reportWithdrawn, role: .prefsBody, colour: .fixed(.bodyText))
            case .tooLate:
                PrefsText(RoomCopy.reportTooLate, role: .prefsBody, colour: .fixed(.bodyText))
            }
        } footer: {
            switch model.state {
            case .editing:
                button(RoomCopy.cancel) { close() }.keyboardShortcut(.cancelAction)
                button(RoomCopy.sendButton, kind: .primary, reach: .others) { model.send(reason: reason) }.keyboardShortcut(.defaultAction)
            case .sending, .withdrawing:
                EmptyView()
            case .sent, .withdrawn, .tooLate:
                button(RoomCopy.done, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            case .waiting:
                button(RoomCopy.reportDontSend, reach: .others) { model.dontSend() }
                button(FormsCopy.close, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// One of Slack's footer buttons titled `title`; Send Report, which files the report with the server's
    /// administrators, and Don't Send, which removes it, refuse the first click from another app (`reach`).
    private func button(_ title: String, kind: PrefsButtonKind = .standard, reach: FirstClickReach = .onlyHere, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PrefsButtonStyle(kind)).firstClick(reach).fixedSize().accessibilityLabel(title)
    }
}
