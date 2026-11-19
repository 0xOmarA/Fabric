package import FabricCore
package import AppKit
package import Foundation
package import FabricPresentation
package import SwiftUI
internal import FabricStrings

/// Hosts every form of FabricUI in a view controller (ES 1.8.1: forms are SwiftUI inside `NSHostingController`, the
/// window chrome, sheets and split views stay AppKit).
///
/// The app role presents the controller as a sheet, a window's content or a Settings pane. Each function takes the
/// model of its form, so the view is always a view over one model and nothing else.
///
/// ```swift
/// window.contentViewController = FormHosting.signIn(model, options: window.options)
/// ```
@MainActor
package enum FormHosting {
    /// The sign-in pages of the setup window (DESIGN 3.22), over `model`, drawn with the window's display settings
    /// `options`.
    package static func signIn(_ model: SignInModel, options: DisplayOptionsSource) -> NSViewController {
        SetupFlowController(model: model, appIcon: NSApplication.shared.applicationIconImage, options: options)
    }

    /// The re-authentication sheet of a soft-logged-out account: a page of the sign-in window (DESIGN 3.22.10), drawn
    /// with the window's display settings `options`, in a sheet on the main window (`dialogWindow`); its Cancel, while no
    /// attempt runs, calls `close`.
    package static func reauthentication(
        _ model: ReauthenticationModel, options: DisplayOptionsSource, close: @escaping () -> Void
    ) -> NSViewController {
        SetupReauthenticationController(model: model, options: options, close: close)
    }

    /// The interactive-authentication sheet of an operation that parked for the user, on an account of `server`: each
    /// stage a page of the sign-in window (DESIGN 3.22.12), drawn with the window's display settings `options`, in a
    /// sheet on the window that asked (`dialogWindow`).
    package static func authenticationStage(_ model: UIAStageModel, server: String? = nil, options: DisplayOptionsSource) -> NSViewController {
        SetupStageController(model: model, server: server, options: options)
    }

    /// The sheet window of `authenticationStage` and `reauthentication` (DESIGN 3.22.10), which the window that asked
    /// begins as a sheet: titled only so it can be a sheet (by the controller's title, which follows the page), its
    /// title bar transparent and without buttons, the page drawn to the window's edges, not resizable, and as large as
    /// the page asks (`preferredContentSize`: 520 pt wide and as tall as the page's column).
    package static func dialogWindow(_ controller: NSViewController) -> SheetWindow {
        let window = SheetWindow(contentViewController: controller)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.preferredContentSize)
        return window
    }

    /// Settings → Notifications.
    package static func notificationSettings(_ model: NotificationSettingsModel, actions: any BannerActions) -> NSViewController {
        NSHostingController(rootView: NotificationSettingsView(model: model, actions: actions, accountPicker: nil).padding(32))
    }

    /// The verification sheet, scanning with `cameras`' camera.
    package static func verification(_ model: VerificationSheetModel, cameras: any QRCodeCameras, close: @escaping () -> Void) -> NSViewController {
        NSHostingController(rootView: VerificationSheetView(model: model, cameras: cameras, close: close))
    }

    /// Settings → Accounts → Sessions.
    package static func sessions(_ model: SessionsModel, open: @escaping (URL) -> Void) -> NSViewController {
        NSHostingController(rootView: SessionsView(model: model, open: open).frame(width: PreferencesRows.measure).padding(32))
    }

    /// Settings → Storage.
    package static func storage(_ model: StorageSettingsModel) -> NSViewController {
        NSHostingController(rootView: StoragePane(model: model, accounts: [], keepAll: { _, _ in }, remeasure: { _ in }).padding(32))
    }

    /// Settings → Advanced.
    package static func logExport(_ model: LogExportModel, chooser: any FileChoosing) -> NSViewController {
        NSHostingController(rootView: LogExportRows(model: model, chooser: chooser).frame(width: PreferencesRows.measure, alignment: .leading).padding(20))
    }

    /// New Group or Room, or Create Space when `context` says so, opened in `context`, suggesting `people` on its People
    /// step, and closed by `close`.
    package static func createRoom(
        _ model: CreateRoomModel, context: NewRoomContext = NewRoomContext(), people: PeopleSuggestionsModel? = nil,
        photos: (any SuggestionPhotos)? = nil, close: (() -> Void)? = nil
    ) -> NSViewController {
        CreateRoomSheetController(model: model, context: context, people: people, photos: photos, close: close)
    }

    /// Add People to the room or space `title` names, naming `server` while its user directory is read.
    package static func invite(
        _ model: InviteModel, title: InviteTitle? = nil, server: String = "", photos: (any SuggestionPhotos)? = nil,
        avatars: (any RoomAvatarImages)? = nil, close: @escaping () -> Void
    ) -> NSViewController {
        InviteSheetController(model: model, title: title, server: server, photos: photos, avatars: avatars, close: close)
    }

    /// The room settings form, whose Choose Photo… asks `chooser` for a picture.
    package static func roomSettings(_ model: RoomSettingsModel, chooser: any FileChoosing) -> NSViewController {
        RoomSettingsTabController(model: model, chooser: chooser)
    }

    /// Browse Public Rooms in a sheet of its own, listing the server's rooms as it opens, its Ask to Join popovers shown
    /// through `presentation`; the address band's Open hands the room it names to `open`, a world-readable row's View
    /// hands its room to `preview` (no View without it), and its close button and Escape call `close`.
    package static func directory(
        _ model: DirectoryModel, server: String = "", presentation: SurfacePresentation = .onScreen, open: ((RoomLink) -> Void)? = nil,
        preview: ((PublicRoomSummary) -> Void)? = nil,
        createAccount: (() -> Void)? = nil, close: @escaping () -> Void
    ) -> NSViewController {
        let page = DirectoryPageController(model: model, server: server, placement: .window(CGSize(width: 820, height: 640)), presentation: presentation)
        page.openRoom = open
        page.openPreview = preview
        page.createAccount = createAccount
        page.close = close
        return page
    }

    /// The space browser of the space named `spaceName` with `topic`, in a sheet of its own; Return on a joined child's
    /// row hands it to `open`, and its close button and Escape call `close`.
    package static func spaceExplorer(
        _ model: SpaceExplorerModel, spaceName: String = "", topic: String? = nil, open: ((RoomId) -> Void)? = nil, close: @escaping () -> Void
    ) -> NSViewController {
        let page = SpaceBrowserPageController(model: model, spaceName: spaceName, topic: topic, placement: .window(CGSize(width: 820, height: 640)))
        page.openJoined = open
        page.close = close
        return page
    }

    /// The report form, a Slack dialog in a window titled "Report" whose titlebar shows no second title.
    package static func report(_ model: ReportModel, close: @escaping () -> Void) -> NSViewController {
        SlackDialogHostingController(rootView: ReportView(model: model, close: close), title: RoomCopy.reportTitle)
    }

    /// A conversation's Activity sheet (DESIGN 3.8.8.5).
    package static func activityLines(_ model: ConversationActivityModel, close: @escaping () -> Void) -> NSViewController {
        SlackDialogHostingController(rootView: ConversationActivityView(model: model, close: close), title: L10n.activitySheetTitle())
    }

    /// One of Privacy & Security's encryption input sheets (Enter Recovery Key…, Import Keys…, Set Up Recovery…) over the
    /// account's security actions, for a sheet of the main window: the sheet an unreadable message's fix and the foot's
    /// reminder open where they were pressed, the same sheet as the pane's (the lead's decision of 2026-11-18).
    package static func encryptionSheet(
        _ sheet: EncryptionSheet, actions: SecurityActionModel, chooser: any FileChoosing, close: @escaping () -> Void
    ) -> NSViewController {
        NSHostingController(rootView: SecurityInputSheetView(sheet: sheet.input, actions: actions, chooser: chooser, close: close))
    }
}

/// The two form layouts of DESIGN.md C18.
///
/// Settings panes take Messages' classic columns (D13, owner decision 4): labels trailing-aligned in a column and ending
/// in colons, controls in the second column, checkboxes for on and off, pop-up pickers for choices, push buttons for
/// actions. Sheets (New Group, Room Settings, verification) take the grouped style: `Section` headers and footers,
/// switches, `LabeledContent` for read-only values. Explanations sit in footers (grouped) or as secondary text under
/// the control (columns).
nonisolated package enum FormLayout: Sendable, Hashable, CaseIterable {
    /// A Settings pane: `.formStyle(.columns)`, checkboxes, menu pickers.
    case settingsColumns
    /// A sheet form: `.formStyle(.grouped)`, switches.
    case groupedSheet
}

/// The C18 form wrappers on any SwiftUI view.
extension View {
    /// Applies the C18 wrapper of `layout`: the form style, the toggle style and the picker style it takes.
    @MainActor
    @ViewBuilder
    package func fabricForm(_ layout: FormLayout) -> some View {
        switch layout {
        case .settingsColumns:
            ColumnsFormFrame(content: formStyle(.columns).toggleStyle(.checkbox).pickerStyle(.menu))
        case .groupedSheet:
            formStyle(.grouped).toggleStyle(.switch).pickerStyle(.menu)
        }
    }
}

/// A section break in a columns form (DESIGN.md C18, [M 45a]): a separator across the whole pane, `inset` from its
/// sides, where a plain `Divider` in a columns form would sit in the control column only. It reads the pane's width and
/// its own place in the pane from the `fabricForm(.settingsColumns)` wrapper, so it works only inside one; elsewhere it
/// draws the plain divider.
///
/// ```swift
/// Toggle(L10n.settingsSendReadReceipts(), isOn: $model.sendsReceipts)
/// FormSectionBreak()
/// Picker(L10n.settingsKeepMessages(), selection: $model.keep) { … }
/// ```
package struct FormSectionBreak: View {
    /// The pane's width, from the wrapper.
    @Environment(\.columnsFormWidth) private var paneWidth

    /// The separator's distance from each side of the pane [M 45a: 20 to 580 pt in the 600 pt window].
    package static let inset: CGFloat = 20

    /// A section break.
    package init() {}

    /// The separator, moved from the control column to the pane's leading inset and as wide as the pane allows.
    package var body: some View {
        GeometryReader { proxy in
            if let paneWidth {
                let leading = proxy.frame(in: .named(ColumnsFormFrame<EmptyView>.space)).minX
                Divider()
                    .frame(width: max(0, paneWidth - 2 * Self.inset))
                    .offset(x: Self.inset - leading)
            } else {
                Divider()
            }
        }
        .frame(height: 1)
    }
}

/// The pane around a columns form: it names the coordinate space a `FormSectionBreak` places itself in and hands the
/// pane's width down to it.
private struct ColumnsFormFrame<Content: View>: View {
    /// The name of the pane's coordinate space.
    static var space: String {
        "FabricColumnsForm"
    }

    /// The form.
    let content: Content
    /// The pane's width once laid out.
    @State private var width: CGFloat?

    /// The form in its named space, with its width in the environment.
    var body: some View {
        content
            .environment(\.columnsFormWidth, width)
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }
}

/// The environment value a `FormSectionBreak` reads.
extension EnvironmentValues {
    /// The width of the columns form pane a view is in, while it is in one.
    @Entry var columnsFormWidth: CGFloat? = nil
}

/// An explanation in a columns form (DESIGN.md C18): secondary text in the control column, under the control it
/// explains. Grouped forms put their explanations in section footers, which the system already draws as secondary
/// text.
///
/// ```swift
/// Toggle(L10n.settingsSendReadReceipts(), isOn: $model.sendsReceipts)
/// FormExplanation(L10n.settingsReadReceiptsExplanation())
/// ```
package struct FormExplanation: View {
    /// The explanation's words.
    private let text: String

    /// An explanation reading `text`.
    package init(_ text: String) {
        self.text = text
    }

    /// The words in the secondary label colour.
    package var body: some View {
        Text(verbatim: text).foregroundStyle(.secondary)
    }
}

extension FormHosting {
    /// Hosts a form in an `NSHostingController` whose preferred content size follows the form (DESIGN.md C18, ES
    /// 1.8.1), with the C18 wrapper of `layout` applied, so a pane or sheet takes the size its form needs.
    package static func host<Content: View>(_ content: Content, layout: FormLayout) -> NSViewController {
        let controller = NSHostingController(rootView: content.fabricForm(layout))
        controller.sizingOptions = [.preferredContentSize]
        return controller
    }
}
