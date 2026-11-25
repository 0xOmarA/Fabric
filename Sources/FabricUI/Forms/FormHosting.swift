package import FabricCore
internal import FabricComponents
package import AppKit
package import Foundation
package import FabricPresentation
internal import SwiftUI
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
    /// `options`. An Add Account host supplies its own dismissal for the first page's Cancel.
    package static func signIn(_ model: SignInModel, options: DisplayOptionsSource, cancel: (() -> Void)? = nil) -> NSViewController {
        SetupFlowController(
            model: model, appIcon: NSApplication.shared.applicationIconImage, options: options, openedByAddAccount: cancel != nil,
            cancelAddAccount: cancel)
    }

    /// The re-authentication sheet of a soft-logged-out account: a page of the sign-in window (DESIGN 3.22.10), drawn
    /// with the window's display settings `options`, in a sheet on the main window (`dialogWindow`); its Cancel, while no
    /// attempt runs, calls `close`.
    package static func reauthentication(
        _ model: ReauthenticationModel, options: DisplayOptionsSource, account: String? = nil, close: @escaping () -> Void
    ) -> NSViewController {
        SetupReauthenticationController(model: model, options: options, account: account, close: close)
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
    package static func verification(
        _ model: VerificationSheetModel, cameras: any QRCodeCameras, avatars: (any RoomAvatarImages)? = nil,
        resolve: (@MainActor @Sendable (VerificationPeer) async -> VerificationSubject)? = nil, close: @escaping () -> Void
    ) -> NSViewController {
        let controller = FormSheetHostingController(
            rootView: VerificationSheetView(model: model, cameras: cameras, avatars: avatars, resolve: resolve, close: close),
            title: model.title, titleBarFill: { FabricColor.color(.cardBackground) })
        model.titleChanged = { [weak controller] name in controller?.nameSheet(name) }
        return controller
    }

    /// Settings → Accounts → Sessions.
    package static func sessions(_ model: SessionsModel, open: @escaping (URL) -> Void) -> NSViewController {
        NSHostingController(rootView: SessionsView(model: model, open: open).frame(width: PreferencesRows.measure).padding(32))
    }

    /// Settings → Storage.
    package static func storage(_ model: StorageSettingsModel) -> NSViewController {
        NSHostingController(rootView: StoragePane(model: model, accounts: [], remeasure: { _ in }).padding(32))
    }

    /// New Group or Room, or Create Space when `context` says so, opened in `context`, suggesting `people` on its People
    /// step, and closed by `close`.
    package static func createRoom(
        _ model: CreateRoomModel, context: NewRoomContext = NewRoomContext(), people: PeopleSuggestionsModel? = nil,
        photos: (any SuggestionPhotos)? = nil, spacePhotos: (any RoomAvatarImages)? = nil, close: (() -> Void)? = nil
    ) -> CreateRoomSheetController {
        CreateRoomSheetController(model: model, context: context, people: people, photos: photos, spacePhotos: spacePhotos, close: close)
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
        _ model: SpaceExplorerModel, spaceName: String = "", topic: String? = nil, avatars: (any RoomAvatarImages)? = nil, open: ((RoomId) -> Void)? = nil,
        close: @escaping () -> Void
    ) -> NSViewController {
        let page = SpaceBrowserPageController(model: model, spaceName: spaceName, topic: topic, placement: .window(CGSize(width: 820, height: 640)))
        page.avatars = avatars
        page.openJoined = open
        page.close = close
        return page
    }

    /// The report form, with the target's title in the in-sheet header and the window's accessibility name; a sent person
    /// report offers `block` beside Done (C-162).
    package static func report(
        _ model: ReportModel, subject: ReportSubject, avatars: (any RoomAvatarImages)? = nil, block: (title: String, run: () -> Void)? = nil,
        close: @escaping () -> Void
    ) -> NSViewController {
        FormSheetHostingController(
            rootView: ReportView(model: model, subject: subject, avatars: avatars, close: close, block: block), title: subject.title,
            titleBarFill: { FabricColor.color(.cardBackground) })
    }

    /// A conversation's Activity sheet (DESIGN 3.8.8.5).
    package static func activityLines(_ model: ConversationActivityModel, close: @escaping () -> Void) -> NSViewController {
        FormSheetHostingController(
            rootView: ConversationActivityView(model: model, close: close), title: L10n.activitySheetTitle(), titleBarFill: { FabricColor.color(.cardBackground) }
        )
    }

    /// Verify This Mac (3.14.11) offering `choices`, for a sheet of the main window: the banner's Verify… asks how there,
    /// where it was pressed, as Settings' Verify This Mac… does (A150). `choose` hears the way the person chose.
    package static func verifyThisMac(
        _ choices: VerifyThisMacChoices, close: @escaping () -> Void, choose: @escaping (VerifyThisMacChoice) -> Void
    ) -> NSViewController {
        FormSheetHostingController(rootView: VerifyThisMacSheet(choices: choices, close: close, choose: choose), title: VerifyThisMacCopy.title)
    }

    /// One of Privacy & Security's encryption input sheets (Enter Recovery Key…, Import Keys…, Set Up Recovery…) over the
    /// account's security actions, for a sheet of the main window: the sheet an unreadable message's fix and the foot's
    /// reminder open where they were pressed, the same sheet as the pane's (the lead's decision of 2026-11-18).
    package static func encryptionSheet(
        _ sheet: EncryptionSheet, actions: SecurityActionModel, chooser: any FileChoosing, close: @escaping () -> Void
    ) -> NSViewController {
        // The main window opens input sheets only; Verify This Mac, a choice with no input, opens from Settings alone, and
        // its own way on to the recovery key is this sheet.
        let input = sheet.input ?? .enterRecovery
        return FormSheetHostingController(
            rootView: SecurityInputSheetView(sheet: input, actions: actions, chooser: chooser, close: close),
            title: SecurityInputSheet.title(of: input)
        )
    }
}
