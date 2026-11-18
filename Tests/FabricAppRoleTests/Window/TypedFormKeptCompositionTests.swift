import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Synchronization
import Testing

/// A form on the main window holding what the person typed is never closed by a password sheet a Settings operation asks
/// for (the fourth audit's S-B1, the other way). Before, Change Password's sheet replaced New Room, Invite People or
/// Report with what was typed in it. Now the sheet waits: the form and its text stay, Settings says the operation needs
/// the password once the form in the main window is finished or closed, with Show Main Window, which brings the main
/// window forward; when the form closes, the password sheet shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TypedFormKeptCompositionTests {
    /// The forms that hold what the person typed.
    enum Kind: String, CaseIterable, Sendable {
        /// File › New Room.
        case newRoom
        /// Room Info › Invite People.
        case invite
        /// Room Info › Report Room.
        case report
    }

    /// What the person typed into the form's first field.
    static let typed = "Plans for Friday"

    /// The form is open with text in its first field when Change Password asks for the password: the form, the same
    /// sheet with the same text, stays; Settings says the sheet waits; Show Main Window brings the main window forward;
    /// once the form closes, the password sheet shows and Settings stops saying it waits.
    @Test(arguments: Kind.allCases)
    func aFormWithTypedTextStaysAndThePasswordSheetWaitsForIt(kind: Kind) async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let window = open.window
        guard case .offscreen(let surfaces) = window.parts.presentation else {
            Issue.record("the window under test presents on screen")
            return
        }
        open.scene.transport.answer(.post, "/_matrix/client/v3/account/password", status: 401, body: SettingsCompositionTests.passwordChallenge)
        try await Self.open(kind, in: open)
        let shown = try #require(window.form, "\(kind) did not open")
        let field = try #require(Self.firstField(in: shown.window), "\(kind) has no text field")
        field.stringValue = Self.typed
        let stages = open.session.settings.stages
        let security = open.session.settings.accountSecurity
        let end = ChangeEnd()
        let change = open.scene.time.activity.root("test.changePassword") {
            end.set(await security.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep))
        }

        // Act
        await open.scene.settle { window.heldStage != nil }
        let keptSheet = window.form?.window === shown.window
        let keptText = field.stringValue
        let waits = window.settingsModel.authenticationWaitsForForm
        let sheetWhileHeld = SettingsCompositionTests.showsStageSheet(window.form, of: stages)
        let forwardBefore = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        window.settingsModel.showMainWindow?()
        let forwardAfter = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        window.closeForm()
        await open.scene.settle { SettingsCompositionTests.showsStageSheet(window.form, of: stages) }
        let sheetAfterClose = SettingsCompositionTests.showsStageSheet(window.form, of: stages)
        let waitsAfterClose = window.settingsModel.authenticationWaitsForForm
        stages.cancel()
        await open.scene.settle { end.ended }
        change.cancel()
        await open.close()

        // Assert
        #expect(keptSheet, "\(kind) was closed")
        #expect(keptText == Self.typed)
        #expect(waits)
        #expect(!sheetWhileHeld)
        #expect(forwardAfter == forwardBefore + 1)
        #expect(sheetAfterClose)
        #expect(!waitsAfterClose)
        #expect(window.statistics.stagesHeldForForms == 1)
    }

    /// Opens `kind` on the shown room's window as its menu does.
    static func open(_ kind: Kind, in open: OpenWindow) async throws {
        let window = open.window
        switch kind {
        case .newRoom:
            await open.scene.settled { window.perform(.newRoom) }
        case .invite, .report:
            open.session.open(open.rooms[0], origin: .keyboard)
            window.showRoomInfo()
            await open.commandsSettled()
            await open.scene.settled {
                let info = window.inspector.shown as? RoomInfoController
                if kind == .invite {
                    info?.invite(nil)
                } else {
                    info?.report(nil)
                }
            }
        }
    }

    /// The first text field the person can type in, in the sheet's view tree.
    static func firstField(in sheet: NSWindow) -> NSTextField? {
        var pending: [NSView] = sheet.contentView.map { [$0] } ?? []
        while !pending.isEmpty {
            let view = pending.removeFirst()
            if let field = view as? NSTextField, field.isEditable {
                return field
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }
}

/// Whether the password change the test started ended.
private final class ChangeEnd: Sendable {
    /// Whether it ended.
    private let done = Mutex(false)

    /// Whether it ended.
    var ended: Bool {
        done.withLock { $0 }
    }

    /// It ended, however.
    func set(_ outcome: PasswordChangeOutcome) {
        done.withLock { $0 = true }
    }
}
