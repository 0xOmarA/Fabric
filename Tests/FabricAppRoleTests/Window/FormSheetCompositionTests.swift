import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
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
    /// form, with no title bar text and no window buttons, all through the production composition. A form window built
    /// without a title ("Untitled" in the system's title bar) or as a window of its own fails it.
    @Test func everyFormOpensAsANamedSheetOnTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let space = try RoomId("!space:fabric.test")
        transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200,
            body: #"{"rooms":[{"room_id":"!space:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"}]}"#)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        var looks: [SheetLook?] = []

        // Act
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.joinRoom) }
        looks.append(Self.look(of: "directory", in: open))
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.newRoom) }
        looks.append(Self.look(of: "new group", in: open))
        await open.openRoom(open.rooms[0])
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.report(nil) }
        looks.append(Self.look(of: "report", in: open))
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        looks.append(Self.look(of: "invite", in: open))
        open.session.show(space, anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { (open.window.inspector.shown as? RoomInfoController)?.buttons.contains(.explore) == true }
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.explore(nil) }
        looks.append(Self.look(of: "space explorer", in: open))
        let settings = open.session.settings
        await open.scene.settled { settings.presentStage(settings.stages) }
        looks.append(Self.look(of: "authentication stage", in: open))
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await open.scene.settled(throwing: { try await registry.account(open.account.key) }) else {
            Issue.record("the account has no registry row")
            await open.close()
            return
        }
        _ = try await open.scene.settled(throwing: {
            try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        })
        try #require(open.composition.bannerActions).perform(.reauthenticate)
        await open.commandsSettled()
        looks.append(Self.look(of: "sign in again", in: open))
        await open.close()

        // Assert
        let expected: [SheetLook?] = [
            .expected("directory", FormsCopy.browseTitle), .expected("new group", FormsCopy.newGroupTitle), .expected("report", RoomCopy.reportTitle),
            .expected("invite", "\(FormsCopy.addPeopleTo) Room 0"), .expected("space explorer", FormsCopy.conversationsIn("Work")),
            .expected("authentication stage", AuthCopy.stageTitle), .expected("sign in again", AuthCopy.reauthTitle),
        ]
        #expect(looks == expected, "\(looks.map { $0?.description ?? "no form" }.joined(separator: "\n"))")
    }
}
