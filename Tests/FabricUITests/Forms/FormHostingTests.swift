import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import Foundation
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// A banner actions stand-in that records the buttons pressed.
final class RecordingBannerActions: BannerActions {
    /// The buttons pressed.
    private(set) var pressed: [BannerButton] = []

    /// Records the button.
    func perform(_ button: BannerButton) {
        pressed.append(button)
    }
}

/// An empty storage access for the hosting tests.
struct EmptyDamagedStateAccess: DamagedUIStateAccess {
    /// Nothing is kept.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] { [] }
    /// Nothing to read.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        DraftSalvage(drafts: [], skippedRows: 0, readToTheEnd: true)
    }
    /// Nothing to remove.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {}
}

/// A draft restorer that restores everything.
struct EagerDraftRestorer: DraftRestoring {
    /// Restores.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome { .restored }
}

/// Every form hosted in a view controller renders at a size, in every screen the tests can reach without a window
/// server, so a view body that cannot render (a crash, an empty layout) fails here and not in the owner's hands. The
/// accessibility labels of the controls are checked by lint L14 on the sources; the live accessibility audit is the
/// client walk of `SwiftUIFormsAccessibilityTests` (FabricAppRoleTests).
@MainActor
struct FormHostingTests {
    /// Choosing again replaces a leading status badge without eating a character of the message.
    @Test func choosingAStatusEmojiKeepsTheRestOfTheEditableStatus() {
        #expect(StatusSheet.status("", choosing: "🏝️") == "🏝️ ")
        #expect(StatusSheet.status(" In a meeting", choosing: "📆") == "📆 In a meeting")
        #expect(StatusSheet.status("👩🏽‍💻 In a meeting", choosing: "☕️") == "☕️ In a meeting")
        #expect(StatusSheet.status("1 hour 🛴", choosing: "🏡") == "🏡 1 hour 🛴")
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.string = "☕️ Working"
        editor.setSelectedRange(NSRange(location: "☕️ Wor".utf16.count, length: 0))
        let edited = StatusSheet.status(editor.string, choosing: "👩🏽‍💻", in: editor)
        #expect(edited == "👩🏽‍💻 Working")
        #expect(editor.selectedRange() == NSRange(location: "👩🏽‍💻 Wor".utf16.count, length: 0))
    }

    /// A key reaches the visible form that owns it, and the menu can still target the window.
    @Test func hostedKeysReachTheVisibleFormThatOwnsTheirBinding() throws {
        // Arrange
        let window = ShellWindow(size: ShellWindow.minimumSize, movementLog: nil)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bindings = ShortcutBindings()
        let first = FormSheetKeyView(frame: .zero, bindings: bindings)
        let second = FormSheetKeyView(frame: .zero, bindings: bindings)
        let content = try #require(window.contentView)
        content.addSubview(first)
        content.addSubview(second)
        let command = SearchCallFileShortcuts.restoreShortcutDefaults
        var restored = 0
        first.show([SheetShortcutAction(ComposerShortcuts.cancelPrompt, perform: {})])
        second.show([SheetShortcutAction(command) { restored += 1 }])
        let key = MenuKeyEquivalent("ṝ", [.command, .option, .control])
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.key, charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: 0))

        // Act
        let assigned = bindings.set([key], for: command)
        let menuTarget = window.shortcutTarget(for: command.id)
        let windowTarget = window.shortcutTarget(for: WindowShortcuts.settings.id)
        let handled = window.takeHostedFormShortcut(event)
        second.isHidden = true
        let afterHide = window.takeHostedFormShortcut(event)
        let targetAfterHide = window.shortcutTarget(for: command.id)

        // Assert
        #expect(assigned == .available && handled && restored == 1)
        #expect(!afterHide)
        #expect(menuTarget === second && windowTarget === window && targetAfterHide === window)
    }

    /// The size a hosted form asks for after layout.
    private static func fittingSize(_ controller: NSViewController) -> CGSize {
        let view = controller.view
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.layoutSubtreeIfNeeded()
        return view.fittingSize
    }

    /// A room of the scenarios.
    private static let room = try! RoomId("!lobby:example.org")

    /// Whether `size` is a real size.
    private static func isRendered(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite
    }

    /// Every sheet of the sign-in family renders: the sign-in window's pages, the re-authentication sheet and the stage
    /// sheet, which waits for its first stage.
    @Test func authenticationFormsRender() throws {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let completion = ScriptedAccountCompletion(.failure(.identifiers))
        let signIn = SignInModel(backend: backend, accounts: completion, deviceName: nil, time: ManualTimeSource().timeSource)
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        let reauth = ReauthenticationModel(backend: ScriptedReauthBackend { .deviceReplaced }, options: options)

        // Act
        let sizes = [
            Self.fittingSize(FormHosting.signIn(signIn, options: .fixed(.standard))),
            Self.fittingSize(FormHosting.reauthentication(reauth, options: .fixed(.standard), account: "@noor:example.org") {}),
            Self.fittingSize(FormHosting.authenticationStage(stages, server: "example.org", options: .fixed(.standard))),
        ]

        // Assert
        #expect(sizes.allSatisfy(Self.isRendered), "\(sizes)")
    }

    /// The settings panes render.
    @Test func settingsPanesRender() async throws {
        // Arrange
        let actions = RecordingBannerActions()
        let snapshot = NotificationSettingsSnapshot(
            effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on,
            agent: .unavailable(.loginItemNeedsApproval), groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on,
            keywords: ["fabric"], roomRules: [RoomRuleEntry(room: Self.room, name: UserText("Plans"), setting: .mute)], everythingOff: true)
        let notifications = NotificationSettingsModel(snapshot: snapshot, controller: ScriptedNotificationController { .applied }, time: ManualTimeSource().timeSource)
        let storage = StorageSettingsModel(access: EmptyDamagedStateAccess(), drafts: EagerDraftRestorer(), time: ManualTimeSource().timeSource)
        let sessions = SessionsModel(manager: ScriptedDeviceManager(listing: .listed([])), stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let logs = LogExportModel(exporter: ScriptedLogExporter { .failed(.readFailed) }, time: ManualTimeSource().timeSource)

        // Act
        let settings = SettingsModel()
        let destinations: [SettingsPaneBody] = [
            .notifications(notifications, actions: actions, settings: settings), .storage(storage, accounts: []), .devices(sessions, open: { _ in }),
        ]
        let sizes = destinations.map { destination in
            Self.fittingSize(NSHostingController(rootView: SettingsColumnView(model: settings, content: SettingsColumnContent { _ in destination })))
        } + [Self.fittingSize(ExportLogsSheet(model: logs, chooser: PanelFileChooser()) { _ in })]

        // Assert
        #expect(sizes.allSatisfy(Self.isRendered))
    }

    /// The room forms render.
    @Test func roomFormsRender() throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let create = CreateRoomModel(creator: gateways, time: ManualTimeSource().timeSource)
        let invite = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let settings = RoomSettingsModel(
            room: Self.room, settings: RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed), editor: gateways, time: ManualTimeSource().timeSource)
        let directory = DirectoryPageController(
            model: DirectoryModel(directory: gateways, time: ManualTimeSource().timeSource), server: "", placement: .window(CGSize(width: 820, height: 640)))
        let space = SpaceExplorerModel(space: Self.room, browser: gateways, time: ManualTimeSource().timeSource)
        let report = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)
        let subject = ReportSubject(target: report.target, server: try ServerName("example.org"), name: "Plans")

        // Act
        let sizes = [
            Self.fittingSize(FormHosting.createRoom(create)), Self.fittingSize(FormHosting.invite(invite, close: {})),
            Self.fittingSize(FormHosting.roomSettings(settings, chooser: FixedFileChooser(destination: nil, source: nil))), Self.fittingSize(directory),
            Self.fittingSize(SpaceBrowserPageController(model: space, spaceName: "", topic: nil, placement: .window(CGSize(width: 820, height: 640)))), Self.fittingSize(FormHosting.report(report, subject: subject, close: {})),
        ]

        // Assert
        #expect(sizes.allSatisfy(Self.isRendered))
    }
}
