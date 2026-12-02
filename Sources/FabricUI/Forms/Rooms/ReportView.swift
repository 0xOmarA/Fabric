internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import SwiftUI

/// C67's report form, with the report subject, receiving server and C68 message preview when reporting a message.
/// A message report offers its reasons as a radio group above the optional words (C-161), the chosen one leading what
/// the server is sent. The optional reason uses the shared text area. Cancel and Report use the standard form footer. While the model
/// sends, the progress row explains that the report can't be taken back once sent and that closing does not stop it, with
/// no button that claims to; then the result. When the server has not answered in time the form says the report is
/// still on its way and offers Close and Don't Send, which takes it back only while nothing of it has left this Mac and
/// says which happened. Never the system's title font, secondary text, bezelled field or push buttons.
///
/// ```swift
/// ReportView(model: model, subject: subject, avatars: avatars) { dismiss() }
/// ```
struct ReportView: View {
    /// The model whose state is shown.
    let model: ReportModel
    /// The same target the command will send, named for the reader.
    let subject: ReportSubject
    /// The message sender's account-scoped pictures.
    let avatars: (any RoomAvatarImages)?
    /// Closes the sheet.
    let close: () -> Void
    /// A person report's way to block them once it is sent ("Block Alex…" and what it does), where the account can
    /// block that person and has not; nil otherwise (C-162).
    var block: (title: String, run: () -> Void)? = nil
    /// The reason field.
    @State private var reason = ""
    /// The chosen reason of a message report, an index of the model's `reasonChoices`; -1 while none is chosen.
    @State private var choice = -1

    /// The reason's fewest and most lines.
    static let reasonLines = 3...6

    /// One page per state.
    var body: some View {
        FormSheet(model.submissionBlocked ? "Report Couldn’t Be Sent" : subject.title, size: subject.size, close: close) {
            switch model.state {
            case .editing(_, let failure) where model.submissionBlocked:
                PrefsText(subject.title, role: .prefsBody, colour: .fixed(.bodyText))
                if let message = subject.message, case .event(let room, _) = model.target {
                    ReportMessageTarget(message: message, room: room, avatars: avatars)
                }
                if model.reasonChoices.indices.contains(choice) {
                    PrefsText(model.reasonChoices[choice], role: .prefsLabel, colour: .fixed(.bodyText))
                }
                if !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    PrefsText(reason, role: .prefsBody, colour: .fixed(.bodyText)).lineLimit(3)
                }
                if let failure {
                    PrefsErrorLine(subject.sentence(of: failure))
                }
            case .editing(let problem, let failure):
                PrefsText(subject.explanation, role: .prefsDescription, colour: .fixed(.metaText))
                if let message = subject.message, case .event(let room, _) = model.target {
                    ReportMessageTarget(message: message, room: room, avatars: avatars)
                }
                if !model.reasonChoices.isEmpty {
                    PrefsRadioGroup(RoomCopy.reportReasonQuestion, options: model.reasonChoices.map { PrefsRadioOption($0) }, selection: $choice)
                }
                PrefsTextArea(RoomCopy.reasonField, text: $reason, lines: Self.reasonLines.lowerBound, maxLines: Self.reasonLines.upperBound)
                if let problem {
                    PrefsErrorLine(RoomCopy.problem(problem))
                }
                if let failure {
                    PrefsErrorLine(subject.sentence(of: failure))
                }
            case .sending:
                progress(RoomCopy.reportSending)
                PrefsText(RoomCopy.reportCannotBeStopped, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            case .sent:
                PrefsText(subject.sentConfirmation, role: .prefsBody, colour: .fixed(.bodyText))
            case .waiting(let withdrawFailed):
                PrefsText(RoomCopy.reportWaiting, role: .prefsBody, colour: .fixed(.bodyText))
                if withdrawFailed {
                    PrefsErrorLine(RoomCopy.reportNotTakenBack)
                }
            case .withdrawing:
                progress(RoomCopy.reportTakingBack)
            case .withdrawn:
                PrefsText(RoomCopy.reportWithdrawn, role: .prefsBody, colour: .fixed(.bodyText))
            case .tooLate:
                PrefsText(RoomCopy.reportTooLate, role: .prefsBody, colour: .fixed(.bodyText))
            }
        } footer: {
            switch model.state {
            case .editing(_, let failure):
                if model.submissionBlocked {
                    button(FormsCopy.close, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
                } else {
                    button(RoomCopy.cancel) { close() }.keyboardShortcut(.cancelAction)
                    button(failure == nil ? RoomCopy.reportButton : FormsCopy.tryAgain, kind: .primary, reach: .others) {
                        model.send(reason: reason, choice: choice >= 0 ? choice : nil)
                    }.keyboardShortcut(.defaultAction)
                }
            case .sending, .withdrawing:
                EmptyView()
            case .sent:
                if let block {
                    button(block.title) { block.run() }
                }
                button(RoomCopy.done, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            case .withdrawn, .tooLate:
                button(RoomCopy.done, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            case .waiting:
                button(RoomCopy.reportDontSend, reach: .others) { model.dontSend() }
                button(RoomCopy.reportKeepSending, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Pending submission and withdrawal use the shared mark and explanatory row.
    private func progress(_ message: String) -> some View {
        FormFeedbackLine(.progress) {
            SlackSpinner()
        } words: {
            PrefsText(message, role: .prefsBody, colour: .fixed(.bodyText))
        } action: {
            EmptyView()
        }
    }

    /// One of Slack's footer buttons titled `title`; Report, which files the report with the server's
    /// administrators, and Don't Send, which removes it, refuse the first click from another app (`reach`).
    private func button(_ title: String, kind: PrefsButtonKind = .standard, reach: FirstClickReach = .onlyHere, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PrefsButtonStyle(kind)).firstClick(reach).fixedSize().accessibilityLabel(title)
    }
}

/// Embeds the same AppKit C68 preview as the delete confirmation.
private struct ReportMessageTarget: NSViewRepresentable {
    /// The message from the transcript.
    let message: MessagePreview
    /// The message's room for resolving its sender picture.
    let room: RoomId
    /// The active account's avatar source.
    let avatars: (any RoomAvatarImages)?

    /// Builds the sender's portrait and the fitted preview that contains it.
    func makeNSView(context: Context) -> MessageTargetPreviewView {
        let portrait = MessagePreviewCard.portrait()
        if let user = try? UserId(message.senderID) {
            portrait.show(person: user, in: room, from: avatars)
        }
        return MessagePreviewCard.make(message, portrait: portrait)
    }

    /// Keeps the excerpt and spoken label in step with its display facts.
    func updateNSView(_ preview: MessageTargetPreviewView, context: Context) {
        preview.show(MessagePreviewCard.content(message))
    }

    /// Lets the shared renderer cap and measure the same excerpt at the report's width.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MessageTargetPreviewView, context: Context) -> CGSize? {
        let contentWidth = SheetShellSize.compact.width - 2 * SheetShellMetrics.padding
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? contentWidth
        return CGSize(width: width, height: nsView.measuredHeight(for: width))
    }
}
