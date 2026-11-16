internal import AppKit
internal import SwiftUI

/// The report form (ES 1.8.1) in Slack's dialog (`PrefsSheet`, C67, 460 pt): the title "Report" with the close ×, an honest
/// sentence about what a report does in `prefsDescription`, the optional reason in Slack's text area
/// (`PrefsTextArea`), then Cancel and Send Report in Slack's buttons; while it sends, Slack's spinner with "Working…";
/// then the result. Never the system's title font, secondary text, bezelled field or push buttons.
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
    /// The sheet's width: the Report Message sheet's shape (DESIGN.md 3.13.10, 460 pt).
    static let width: CGFloat = 460

    /// One page per state.
    var body: some View {
        PrefsSheet(RoomCopy.reportTitle, width: Self.width, close: close) {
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
                    PrefsText(RoomCopy.working, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            case .sent:
                PrefsText(RoomCopy.reported, role: .prefsBody, colour: .fixed(.bodyText))
            case .timedOut:
                PrefsErrorLine(RoomCopy.timedOut)
            }
        } footer: {
            switch model.state {
            case .editing:
                button(RoomCopy.cancel) { close() }.keyboardShortcut(.cancelAction)
                button(RoomCopy.sendButton, kind: .primary, reach: .others) { model.send(reason: reason) }.keyboardShortcut(.defaultAction)
            case .sending:
                button(RoomCopy.cancel) { model.reset() }.keyboardShortcut(.cancelAction)
            case .sent:
                button(RoomCopy.done, kind: .primary) { close() }.keyboardShortcut(.defaultAction)
            case .timedOut:
                button(RoomCopy.done) { close() }.keyboardShortcut(.cancelAction)
                button(RoomCopy.tryAgain, kind: .primary) { model.reset() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// One of Slack's footer buttons titled `title`; Send Report, which files the report with the server's
    /// administrators, refuses the first click from another app (`reach`).
    private func button(_ title: String, kind: PrefsButtonKind = .standard, reach: FirstClickReach = .onlyHere, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PrefsButtonStyle(kind)).firstClick(reach).fixedSize().accessibilityLabel(title)
    }
}

/// The hosting controller of a Slack dialog shown in a window of its own (the report form): the window takes the
/// dialog's title, so the Window menu, Mission Control and VoiceOver name it, and hides it from the titlebar, which
/// takes the dialog's `cardBackground`, so only the dialog's own title shows, as in Slack. The hidden title bar takes no
/// room from the dialog (no safe area), so it starts at the window's top edge, as its own padding places it.
final class SlackDialogHostingController<Content: View>: NSHostingController<Content> {
    /// A controller of `content` titled `title`.
    init(rootView content: Content, title: String) {
        super.init(rootView: content)
        self.title = title
        safeAreaRegions = []
    }

    /// Not used.
    @available(*, unavailable)
    @MainActor dynamic required init?(coder: NSCoder) {
        nil
    }

    /// Dresses the window before it shows.
    override func viewWillAppear() {
        super.viewWillAppear()
        if let window = FormKit.window(of: view) {
            Self.dress(window, title: title ?? "")
        }
    }

    /// `window` titled `title`, the title hidden and the titlebar in the dialog's background.
    static func dress(_ window: NSWindow, title: String) {
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = FabricColor.color(.cardBackground)
    }
}
