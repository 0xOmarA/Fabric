import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Every form the window presents (`MainWindowController.present`) opens as a sheet on the window, named for VoiceOver
/// and drawing nothing of a window of its own (DESIGN.md 3.30.1, [C67]): no "Untitled" title bar, no traffic lights over
/// the form's own close, as Slack opens its dialogs over its window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FormSheetCompositionTests {
    /// What a presented form's sheet looks like, read from the window holding it.
    struct SheetLook: Equatable, CustomStringConvertible {
        /// The form.
        let form: String
        /// The sheet window's title.
        let title: String
        /// The title its controller carries.
        let controllerTitle: String?
        /// Whether the title bar draws its title.
        let showsTitle: Bool
        /// Whether the title bar draws its own material.
        let drawsTitleBar: Bool
        /// The close, minimise and zoom buttons that show.
        let windowButtons: Int
        /// Whether the sheet is on the main window (or a sheet on it), rather than a window of its own.
        let onMainWindow: Bool

        /// A sheet's look as the window should draw it: titled `title`, no title bar or buttons, on the main window.
        static func expected(_ form: String, _ title: String) -> SheetLook {
            SheetLook(form: form, title: title, controllerTitle: title, showsTitle: false, drawsTitleBar: false, windowButtons: 0, onMainWindow: true)
        }

        /// One line per sheet.
        var description: String {
            "\(form): \"\(title)\" (controller \(controllerTitle ?? "nil")), title shown \(showsTitle), bar drawn \(drawsTitleBar), "
                + "\(windowButtons) window buttons, on the main window \(onMainWindow)"
        }
    }

    /// The look of the form `open`'s window shows now, named `form`.
    static func look(of form: String, in open: OpenWindow) -> SheetLook? {
        guard let shown = open.window.form else {
            return nil
        }
        let sheet = shown.window
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].filter { sheet.standardWindowButton($0)?.isHidden == false }
        var holder = shown.parent
        while let parent = holder?.sheetParent {
            holder = parent
        }
        return SheetLook(
            form: form, title: sheet.title, controllerTitle: sheet.contentViewController?.title, showsTitle: sheet.titleVisibility == .visible,
            drawsTitleBar: !sheet.titlebarAppearsTransparent, windowButtons: buttons.count,
            onMainWindow: holder != nil && holder === open.window.window)
    }

    /// Join Room's directory, New Group or Room, Room Info's Add People and Report Room, a space's Explore Space, an
    /// account operation's authentication stage and Sign In Again each open as a sheet on the main window named for the
    /// form (the stage and Sign In Again by their page's title, once), with no title bar text and no window buttons, all
    /// through the production composition. A form window built without a title ("Untitled" in the system's title bar),
    /// a sheet whose title differs from its controller's, or a window of its own fails it.
    @Test func everyFormOpensAsANamedSheetOnTheWindow() async throws {
        // Arrange
        let open = try await Self.launch()
        var looks: [SheetLook?] = []

        // Act
        try await Self.openEachForm(in: open) { form in
            looks.append(Self.look(of: form, in: open))
        }
        await open.close()

        // Assert
        let expected: [SheetLook?] = [
            .expected("directory", FormsCopy.browseTitle), .expected("new group", FormsCopy.newGroupTitle), .expected("report", RoomCopy.reportTitle),
            .expected("invite", "\(FormsCopy.addPeopleTo) Room 0"), .expected("space explorer", FormsCopy.conversationsIn("Work")),
            .expected("authentication stage", SetupCopy.confirmPasswordTitle), .expected("sign in again", AuthCopy.reauthTitle),
        ]
        #expect(looks == expected, "\(looks.map { $0?.description ?? "no form" }.joined(separator: "\n"))")
    }

    /// Escape closes every one of those seven sheets (DESIGN.md C67 and 3.22.10: "Escape presses Cancel"), Sign In Again
    /// included while it offers its methods, so no form holds the window: the sheet hides the window's close button,
    /// which once closed a form window. A sheet with nothing that answers Escape (Sign In Again's page had no Cancel
    /// while it offered its methods, and its controller no `cancelOperation`) stays up and fails it.
    @Test func escapeClosesEveryFormSheet() async throws {
        // Arrange
        let open = try await Self.launch()
        var closed: [String: Bool] = [:]

        // Act
        try await Self.openEachForm(in: open) { form in
            guard let sheet = open.window.form?.window else {
                return
            }
            await open.scene.settled { Self.pressEscape(in: sheet) }
            _ = await open.scene.settleEnding { open.window.form == nil }
            closed[form] = open.window.form == nil
        }
        await open.close()

        // Assert
        #expect(closed == Dictionary(uniqueKeysWithValues: Self.forms.map { ($0, true) }), "\(closed)")
    }

    /// The forms `openEachForm` opens, in its order.
    static let forms = ["directory", "new group", "report", "invite", "space explorer", "authentication stage", "sign in again"]

    /// A window with one room and the space "Work" holding it, owned, whose wire answers the directory, the space's
    /// hierarchy and the discovery Sign In Again runs.
    static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200,
            body: #"{"rooms":[{"room_id":"!space:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"}]}"#)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        return open
    }

    /// Opens each form of `forms` in turn through the production composition of `open` and runs `shown` with its name
    /// while its sheet shows: Join Room, New Group or Room, Room Info's Report Room and Add People, the space's Explore
    /// Space, the password stage an account operation asks for, and Sign In Again from the soft-logout banner.
    static func openEachForm(in open: OpenWindow, _ shown: @MainActor (String) async -> Void) async throws {
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.joinRoom) }
        await shown("directory")
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.newRoom) }
        await shown("new group")
        await open.openRoom(open.rooms[0])
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.report(nil) }
        await shown("report")
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        await shown("invite")
        open.session.show(try RoomId("!space:fabric.test"), anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { (open.window.inspector.shown as? RoomInfoController)?.buttons.contains(.explore) == true }
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.explore(nil) }
        await shown("space explorer")
        let stages = open.session.settings.stages
        let request = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let asking = open.scene.time.activity.root("test.stage") { _ = await stages.responder(for: .registration).respond(to: request) }
        await open.scene.settle { if case .authentication = open.window.form?.kind { true } else { false } }
        await shown("authentication stage")
        stages.cancel()
        await open.scene.settled { await asking.value }
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await open.scene.settled(throwing: { try await registry.account(open.account.key) }) else {
            Issue.record("the account has no registry row")
            return
        }
        _ = try await open.scene.settled(throwing: {
            try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        })
        try #require(open.composition.bannerActions).perform(.reauthenticate)
        await open.commandsSettled()
        await shown("sign in again")
    }

    /// Presses Escape in `sheet` as AppKit delivers it to a sheet with focus in its form: the sheet's key equivalents
    /// first (a SwiftUI `.cancelAction` button, a button whose key equivalent is Escape), then `cancelOperation:` up the
    /// responder chain from the form's view (the form's view or its controller answers it).
    static func pressEscape(in sheet: NSWindow) {
        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        if let escape, sheet.performKeyEquivalent(with: escape) {
            return
        }
        _ = sheet.contentView?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
    }
}
