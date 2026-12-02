package import AppKit
internal import FabricCore
package import SwiftUI

/// The measured widths of the app's SwiftUI sheets. See DESIGN.md C67, 3.13.10, 3.24 and 3.24.13.
nonisolated package enum SheetShellSize: CaseIterable, Equatable, Sendable {
    /// Short account forms and consent.
    case compact
    /// Verification with an identity row and comparison actions.
    case verification
    /// The report form with its multiline reason.
    case report
    /// Export Logs with a native window title and a single Close action.
    case logExport
    /// The ordinary dialog, including account and recovery forms.
    case standard
    /// Activity with its bounded table body.
    case wideTable
    /// A one-time sign-in code, with dialog chrome.
    case signInCode
    /// A one-field naming form: New Tag (DESIGN 3.4.6).
    case naming
    /// A question about the account (Sign Out of All Devices, Deactivate): as wide as the window's questions (Sign Out),
    /// so the account's neighbouring questions are one size (B-78).
    case confirmation

    /// The sheet's full width, including its insets.
    package var width: CGFloat {
        switch self {
        case .compact: 420
        case .verification: 560
        case .report: 460
        case .logExport: 480
        case .standard: 520
        case .wideTable: 720
        case .signInCode: 440
        case .naming: 400
        case .confirmation: 480
        }
    }

    /// Export Logs names its native window without drawing another title row.
    fileprivate var usesDialogChrome: Bool { self != .logExport }
}

/// How the form's content fits while its heading and actions remain visible.
nonisolated package enum SheetBodyFit: Equatable, Sendable {
    /// The body takes the height of its own fields.
    case fitted
    /// A Settings review can grow to its viewport, then scroll under its fixed actions.
    case settingsReview

    /// The body leaves room for a wrapped heading and footer at Settings' 640 pt minimum.
    package static let reviewMaximumHeight: CGFloat = 380
    /// The least a fitted body scrolls in when its window is too short for it.
    package static let minimumScrollingBody: CGFloat = 120
}

/// Sheet chrome measured in C67, 3.14.9 and 3.24.
nonisolated package enum SheetShellMetrics {
    /// The content inset at each edge.
    package static let padding: CGFloat = 24
    /// The corner radius macOS gives an attached sheet's window, measured from its drawn corner (C-430).
    package static let windowRadius: CGFloat = 16
    /// The dialog's close hit target.
    package static var closeTarget: CGFloat { FormTitleBarStyle.closeTarget }
    /// The dialog's close target inset from the outside edge.
    package static var closeInset: CGFloat { FormTitleBarStyle.sheetCloseInset }
    /// Space separating dialog title and close, body entries, or footer actions.
    fileprivate static let dialogSpacing: CGFloat = 12
    /// The gap between the dialog's heading and its content.
    fileprivate static let dialogBodyGap: CGFloat = 20
    /// The gap between the dialog's content and its actions.
    package static let dialogFooterGap: CGFloat = 24
    /// The gap below verification's title and between its subject and step.
    package static let verificationSubjectGap: CGFloat = 16
    /// The gap from a verification sentence to its step content.
    package static let verificationContentGap: CGFloat = 20
    /// The inset applied to the log-export rows in their sheet host.
    package static let exportRowInset: CGFloat = 20
    /// The trailing and bottom inset for Export Logs' only action.
    fileprivate static let exportFooterInset: CGFloat = 12
    /// The gap above Export Logs' footer.
    fileprivate static let exportFooterGap: CGFloat = 8
    /// The initial Export Logs body height. Longer status messages can grow the sheet.
    fileprivate static let exportBodyHeight: CGFloat = 212
    /// The native Close control's footprint in the Export Logs footer.
    package static let exportCloseSize = CGSize(width: 92, height: 28)
    /// The gap between "Writing the log…" and its progress bar.
    package static let exportBarGap: CGFloat = 8
    /// The widest the export's progress bar grows.
    package static let exportBarWidth: CGFloat = 280
    /// The room a sheet leaves inside its parent window's content below the title bar (K23).
    package static let parentMargin: CGFloat = 12
}

/// A content-fitted SwiftUI sheet with one accessible window title. The caller supplies the styled heading and
/// controls, content state, and permitted actions in reading order. The shell keeps the footer after the body,
/// with optional progress or a utility at the leading edge and dialog actions at the trailing edge.
package struct SheetShell<Heading: View, Close: View, Content: View, Footer: View>: View {
    /// The window's accessible name.
    private let title: String
    /// The measured width and chrome variant.
    private let size: SheetShellSize
    /// The styled heading.
    private let heading: Heading
    /// The supplied close control for a dialog.
    private let close: Close
    /// The fitting rule for the body.
    private let bodyFit: SheetBodyFit
    /// Whether the hosting window can propose a narrower frame.
    private let fitsWidth: Bool
    /// The current form body.
    private let content: Content
    /// The actions in reading order.
    private let footer: Footer
    /// Progress or a utility at the leading edge of the dialog footer.
    private let leading: AnyView?
    /// The surface colour of the sheet.
    private let surface: Color
    /// The most height the attached sheet may take inside its parent window, nil while it is attached to none (K23).
    @State private var room: CGFloat?
    /// The sheet's height less its body's: the heading, the footer and the gaps round them.
    @State private var chrome: CGFloat = 0
    /// The body's height as last laid out.
    @State private var bodyHeight: CGFloat = 0

    /// A sheet with the supplied content and controls. Keyboard shortcuts and activation belong to those controls.
    package init(
        _ title: String, size: SheetShellSize, surface: Color = .clear, leading: AnyView? = nil, bodyFit: SheetBodyFit = .fitted, fitsWidth: Bool = false,
        @ViewBuilder heading: () -> Heading, @ViewBuilder close: () -> Close,
        @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.size = size
        self.surface = surface
        self.leading = leading
        self.bodyFit = bodyFit
        self.fitsWidth = fitsWidth
        self.heading = heading()
        self.close = close()
        self.content = content()
        self.footer = footer()
    }

    /// The fitted sheet. A change to the body remeasures the same view, including when the sheet becomes shorter.
    package var body: some View {
        let dialog = size.usesDialogChrome
        let export = size == .logExport
        VStack(alignment: .leading, spacing: 0) {
            header
            if export {
                content.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SheetShellMetrics.exportRowInset)
                    .frame(width: size.width)
                    .frame(minHeight: SheetShellMetrics.exportBodyHeight, alignment: .top)
            } else {
                fittedBody(spacing: SheetShellMetrics.dialogSpacing)
                    .padding(.top, size == .verification ? SheetShellMetrics.verificationSubjectGap : SheetShellMetrics.dialogBodyGap)
            }
            // A sheet whose actions sit in its body passes no footer: it ends at its body, with no footer row, gap or
            // spacer under it (N28M-27: the recovery key sheet ended 85 pt of empty sheet under Later and I Saved It).
            if !hasNoFooter {
                HStack(spacing: dialog ? SheetShellMetrics.dialogSpacing : nil) {
                    if dialog, let leading {
                        leading
                    }
                    Spacer(minLength: 0)
                    footer
                }
                .padding(.top, size == .logExport ? SheetShellMetrics.exportFooterGap : SheetShellMetrics.dialogFooterGap)
                .padding(.horizontal, export ? SheetShellMetrics.exportFooterInset : 0)
                .padding(.bottom, export ? SheetShellMetrics.exportFooterInset : 0)
            }
        }
        .padding(export ? 0 : SheetShellMetrics.padding)
        .frame(minWidth: fitsWidth ? 0 : size.width, idealWidth: size.width, maxWidth: size.width)
        .fixedSize(horizontal: false, vertical: true)
        .presentationSizing(.fitted)
        .background(surface)
        .ignoresSafeArea(edges: dialog ? .all : [])
        .background(SheetNameMarker(name: title) { room, sheet in
            self.room = room
            if bodyHeight > 0 { chrome = max(0, sheet - bodyHeight) }
        })
    }

    /// Whether the sheet has no footer row: its footer is empty and nothing leads it.
    private var hasNoFooter: Bool {
        Footer.self == EmptyView.self && !(size.usesDialogChrome && leading != nil)
    }

    /// The most height the body may take so the sheet stays inside its parent window (K23: a sheet never leaves its
    /// window); nil while it fits, or before the sheet knows its parent.
    private var bodyLimit: CGFloat? {
        guard let room, chrome > 0 else { return nil }
        return max(SheetBodyFit.minimumScrollingBody, room - chrome)
    }

    /// A Settings body takes its intrinsic height until the scroll viewport is needed.
    @ViewBuilder private func fittedBody(spacing: CGFloat) -> some View {
        if bodyFit == .settingsReview {
            ViewThatFits(in: .vertical) {
                bodyColumn(spacing: spacing).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    bodyColumn(spacing: spacing).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: SheetBodyFit.reviewMaximumHeight)
            }
            .frame(maxHeight: SheetBodyFit.reviewMaximumHeight)
        } else if let bodyLimit {
            // In a window too short for the sheet the body scrolls between the fixed heading and actions (K23); while it
            // fits, the first view keeps the body as it is.
            ViewThatFits(in: .vertical) {
                bodyColumn(spacing: spacing).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    bodyColumn(spacing: spacing).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: bodyLimit)
            }
            .frame(maxHeight: bodyLimit)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
        } else {
            bodyColumn(spacing: spacing)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
        }
    }

    /// The form's body rows in their reading order. Rows hear that the sheet's gaps replace their own Settings gap.
    private func bodyColumn(spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .environment(\.isInSheetBody, true)
    }

    /// One heading, with room for the close control in a dialog.
    @ViewBuilder private var header: some View {
        if size.usesDialogChrome {
            FormTitleBar(style: .sheet) {
                heading
            } close: {
                close
            }
        } else if size == .logExport {
            // The Help sheets draw their title too, at the rows' inset (C-137: an attached sheet shows no window title, so
            // the title reached Accessibility only).
            FormTitleBar(style: .sheet) {
                heading
            } close: {
                close
            }
            .padding(.horizontal, SheetShellMetrics.exportRowInset)
            .padding(.top, SheetShellMetrics.exportRowInset)
        }
    }
}

/// Bridges the current SwiftUI title to the window without adding a visible element.
private struct SheetNameMarker: NSViewRepresentable {
    /// The accessible name.
    let name: String
    /// Told the room the parent window leaves the sheet (nil without a parent) and the sheet's height.
    let report: @MainActor (CGFloat?, CGFloat) -> Void

    /// The marker that names its host when attached.
    func makeNSView(context: Context) -> SheetNameView {
        let view = SheetNameView(name: name)
        view.report = report
        return view
    }

    /// Follows a title change in the same window.
    func updateNSView(_ view: SheetNameView, context: Context) {
        view.name = name
        view.report = report
    }
}

/// Names an attached SwiftUI sheet and keeps its window the size of the form as fields appear and go.
package final class SheetNameView: NSView {
    /// The name the window should announce.
    package var name: String {
        didSet { rename(from: oldValue) }
    }

    /// Updates an attached window when the visible title changes.
    private func rename(from oldName: String) {
        guard name != oldName, let host else {
            return
        }
        Self.name(host, name)
    }

    /// The host supplied by AppKit on attachment.
    private weak var host: NSWindow?
    /// Coalesces successive frame proposals into one AppKit sizing update.
    private var fittingScheduled = false
    /// Told the room the parent window leaves the sheet and the sheet's height, as they change (K23).
    package var report: @MainActor (CGFloat?, CGFloat) -> Void = { _, _ in }
    /// What `report` was last told.
    private var reported: (room: CGFloat?, sheet: CGFloat)?
    /// The parent window whose resizing is followed.
    private var followedParent: NotificationObservation?

    /// A marker for a sheet named `name`.
    package init(name: String) {
        self.name = name
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// A marker is created by the sheet shell.
    package required init?(coder: NSCoder) { nil }

    /// Gives a new host the current name before it presents the sheet.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        host = newWindow
        if let newWindow {
            Self.name(newWindow, name)
        }
    }

    /// Schedules a fit after AppKit finishes attaching the sheet.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleFitting()
    }

    /// Follows the SwiftUI shell's actual measured area when its content changes.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { scheduleFitting() }
    }

    /// Applies fitting outside SwiftUI layout so a native resize cannot re-enter the current layout pass.
    private func scheduleFitting() {
        guard !fittingScheduled else { return }
        fittingScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.fittingScheduled = false
            guard let window = self.host, let parent = window.sheetParent else { return }
            self.follow(parent)
            let room = max(0, parent.contentLayoutRect.height - SheetShellMetrics.parentMargin)
            if self.reported?.room != room || self.reported?.sheet != self.bounds.height {
                self.reported = (room, self.bounds.height)
                self.report(room, self.bounds.height)
            }
            let target = self.bounds.size
            let current = window.contentRect(forFrameRect: window.frame).size
            guard target.width > 0, target.height > 0, target.width.isFinite, target.height.isFinite,
                  abs(target.height - current.height) >= 1 || abs(target.width - current.width) >= 1 else { return }
            window.setContentSize(target)
        }
    }

    /// Fits the sheet again whenever `parent` changes size, so a window made shorter keeps its sheet inside it.
    private func follow(_ parent: NSWindow) {
        guard followedParent == nil else { return }
        followedParent = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: parent, delivery: .mainQueue) {
            [weak self] in
            self?.scheduleFitting()
        }
    }

    /// Applies a nonempty name to the window's accessible title and label.
    package static func name(_ window: NSWindow, _ name: String) {
        guard !name.isEmpty else {
            return
        }
        window.setAccessibilityTitle(name)
        window.setAccessibilityLabel(name)
    }
}

/// Where a form row sits.
extension EnvironmentValues {
    /// True inside a sheet's body, whose own gaps (between rows and above the footer) replace the gap a Settings row
    /// leaves under itself in a pane.
    @Entry package var isInSheetBody = false
}

/// A sheet's edge.
extension View {
    /// A ring just inside the sheet window's rounded edge, so the sheet reads as raised over its dimmed parent window in
    /// dark, where the two surfaces are a few levels apart (C-430).
    package func sheetEdge(_ colour: Color, width: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: SheetShellMetrics.windowRadius, style: .continuous)
                .strokeBorder(colour, lineWidth: width)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
