import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// Server Administration in the production window (DESIGN.md 3.13.16; the requirements audit's item 40): where the
/// account's server advertises v1.18 and grants suspend and lock in `m.account_moderation`, the member menu of another
/// user of the account's server offers "Server Administration" (never the user's own row, and nothing where the server
/// grants nothing); it opens a sheet whose switches show the server's answers once read and the person's sessions; each
/// change asks first, saying what the person will meet; confirmed, it sends the change and the switch moves on the
/// server's acknowledgment; cancelled, nothing is sent; a refusal is said in the sheet.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerAdministrationCompositionTests {
    /// The endpoint that grants each administration action to this account.
    static let capabilitiesPath = "/_matrix/client/v3/capabilities"

    /// Alice's suspension path.
    static let suspendPath = "/_matrix/client/v1/admin/suspend/@alice:fabric.test"
    /// Alice's lock path.
    static let lockPath = "/_matrix/client/v1/admin/lock/@alice:fabric.test"
    /// Alice's whois path.
    static let whoisPath = "/_matrix/client/v3/admin/whois/@alice:fabric.test"
    /// A `/capabilities` answer granting suspend and lock.
    static let granting = #"{"capabilities":{"m.account_moderation":{"suspend":true,"lock":true}}}"#

    /// A window over a room where the account is an admin, its server advertising v1.18 with `capabilities`, Alice's
    /// state and sessions answered.
    static func launch(
        capabilities: String = granting, events: ScriptedSystemEvents = ScriptedSystemEvents(),
        prepare: @escaping (AppScene) -> Void = { _ in }
    ) async throws -> OpenWindow {
        try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [MemberMenuCompositionTests.levels(#"{"@me:fabric.test":100}"#)]], systemEvents: events
        ) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: capabilities, of: account.key)
            scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: capabilities)
            scene.transport.answer(.get, Self.suspendPath, status: 200, body: #"{"suspended":false}"#)
            scene.transport.answer(.get, Self.lockPath, status: 200, body: #"{"locked":false}"#)
            scene.transport.answer(
                .get, Self.whoisPath, status: 200,
                body: #"{"user_id":"@alice:fabric.test","devices":{"DEVONE":{"sessions":[{"connections":[{"ip":"10.0.0.1","last_seen":1700000000000,"user_agent":"Fabric/1.0"}]}]}}}"#)
            prepare(scene)
        }
    }

    /// Opens the Members tab and the sheet of Alice through her member menu, once the server's grant is read.
    static func openAdministration(of open: OpenWindow, waitForReads: Bool = true) async throws -> ServerAdministrationSheet {
        let sheet = try await MemberMenuCompositionTests.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        await open.scene.settle { !open.window.details.administered.isEmpty }
        let menu = try #require(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.alice, in: sheet, window: window))
        let index = try #require(menu.items.firstIndex { $0.title == L10n.serverAdminTitle() }, "\(MemberMenuCompositionTests.titles(menu))")
        menu.performActionForItem(at: index)
        let administration = try #require(open.window.details.administration)
        if waitForReads {
            await open.scene.settle {
                let content = administration.content
                return !content.checkingAccess && content.devices != nil && content.suspend != .reading && content.lock != .reading
            }
        }
        return administration
    }

    /// The switch titled `title` in `sheet`.
    static func box(_ title: String, in sheet: ServerAdministrationSheet) -> FormToggle? {
        TestViews.descendants(of: sheet.view).compactMap { $0 as? FormToggle }.first { $0.accessibilityLabel() == title }
    }

    /// Each confirmed switch is visible while another status or the optional sessions request is still held.
    @Test func theSwitchesSettleBeforeTheOptionalSessionsRead() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.hold(.get, Self.lockPath)
            scene.transport.answer(.get, Self.suspendPath, status: 200, body: #"{"suspended":true}"#)
            scene.transport.hold(.get, Self.whoisPath)
        }

        // Act
        let sheet = try await Self.openAdministration(of: open, waitForReads: false)
        await open.scene.settle { sheet.content.suspend == .shown(isOn: true) }
        let first = sheet.content
        open.scene.transport.answerOnce(.get, Self.lockPath, status: 200, body: #"{"locked":true}"#)
        await open.scene.settle { sheet.content.suspend == .shown(isOn: true) && sheet.content.lock == .shown(isOn: true) }
        let whileHeld = sheet.content
        open.scene.transport.answerOnce(.get, Self.whoisPath, status: 200, body: #"{"user_id":"@alice:fabric.test","devices":{}}"#)
        await open.scene.settle { sheet.content.devices != nil }
        let settled = sheet.content
        await open.close()

        // Assert
        #expect(first.lock == .reading && first.suspend == .shown(isOn: true) && first.readingSessions)
        #expect(whileHeld.suspend == .shown(isOn: true) && whileHeld.lock == .shown(isOn: true))
        #expect(whileHeld.readingSessions && whileHeld.devices == nil)
        #expect(!settled.readingSessions && settled.devices == [])
    }

    /// The menu offers Server Administration on Alice and not on the user's own row; the sheet shows both switches off,
    /// as the server answered, Alice's device and connection, and the footer naming the server.
    @Test func theMemberMenuOffersServerAdministrationOnAnotherLocalUser() async throws {
        // Arrange
        let open = try await Self.launch()
        let members = try await MemberMenuCompositionTests.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        await open.scene.settle { !open.window.details.administered.isEmpty }

        // Act
        let own = MemberMenuCompositionTests.titles(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.me, in: members, window: window))
        let alices = MemberMenuCompositionTests.titles(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.alice, in: members, window: window))
        let sheet = try await Self.openAdministration(of: open)
        let content = sheet.content
        await open.close()

        // Assert
        #expect(alices.contains(L10n.serverAdminTitle()), "\(alices)")
        #expect(!own.contains(L10n.serverAdminTitle()), "\(own)")
        #expect(content.suspend == .shown(isOn: false) && content.lock == .shown(isOn: false))
        #expect(content.devices?.map(\.caption) == ["DEVONE"])
        #expect(content.devices?.first?.connections.map(\.address) == ["10.0.0.1"])
        #expect(content.server == "fabric.test")
    }

    /// Opening refreshes the cached grant. A temporary failed read exposes Retry before any administrator request.
    @Test func anAdministratorReadWaitsForTheRefreshedGrant() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.answer(.get, Self.capabilitiesPath, status: 503, body: #"{"errcode":"M_UNKNOWN","error":"Busy"}"#)
        }
        let requestsBefore = open.scene.transport.requests(.get, Self.capabilitiesPath).count

        // Act
        let sheet = try await Self.openAdministration(of: open, waitForReads: false)
        await open.scene.settle { sheet.content.retryRead }
        let requestCountAfterFailure = open.scene.transport.requests(.get, Self.capabilitiesPath).count
        let readBeforeRetry = open.scene.transport.requests(.get, Self.lockPath)
        let fieldsBeforeRetry = [sheet.content.lock, sheet.content.suspend]
        let retryButtons = TestViews.descendants(of: sheet.view).compactMap { ($0 as? FormWeatherLine)?.button }
        let retry = try #require(retryButtons.first)
        open.scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.granting)
        retry.performClick(nil)
        await open.scene.settle { sheet.content.lock == .shown(isOn: false) }
        let readAfterRetry = open.scene.transport.requests(.get, Self.lockPath)
        let content = sheet.content
        await open.close()

        // Assert
        #expect(requestCountAfterFailure > requestsBefore)
        #expect(fieldsBeforeRetry == [.absent, .absent] && readBeforeRetry.isEmpty)
        #expect(retry.title == FormsCopy.tryAgain && readAfterRetry.count == 1)
        #expect(content.lock == .shown(isOn: false) && content.problem == nil && !content.retryRead)
    }

    /// A forbidden read makes one second grant check, and only proven lost access removes the menu item.
    @Test(arguments: [false, true])
    func aForbiddenReadDistinguishesTheTargetFromLostAccess(retainsGrant: Bool) async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.hold(.get, Self.lockPath)
        }
        let sheet = try await Self.openAdministration(of: open, waitForReads: false)
        await open.scene.settle { !open.scene.transport.requests(.get, Self.lockPath).isEmpty }
        let grantChecks = open.scene.transport.requests(.get, Self.capabilitiesPath).count
        open.scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: retainsGrant ? Self.granting : #"{"capabilities":{}}"#)

        // Act
        open.scene.transport.answerOnce(.get, Self.lockPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        await open.scene.settle { sheet.content.problem != nil }
        let content = sheet.content
        let checkedGrants = open.scene.transport.requests(.get, Self.capabilitiesPath).count
        let offersAdministration = !open.window.details.administered.isEmpty
        await open.close()

        // Assert
        let other = L10n.serverAdminOtherAdministrator(name: UserText(content.person), server: content.server)
        let lost = "Administration data on \(content.server) is unavailable to \(open.account.userId.rawValue)."
        #expect(checkedGrants == grantChecks + 1 && offersAdministration == retainsGrant)
        #expect(content.problem == (retainsGrant ? other : lost) && !content.retryRead)
        #expect(content.suspend == .absent && content.lock == .absent && content.devices == nil)
    }

    /// A server that grants nothing (`m.account_moderation` absent): no Server Administration on Alice.
    @Test func nothingIsOfferedWhereTheServerGrantsNothing() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: #"{"capabilities":{}}"#)
        let members = try await MemberMenuCompositionTests.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        await open.commandsSettled()

        // Act
        let alices = MemberMenuCompositionTests.titles(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.alice, in: members, window: window))
        await open.close()

        // Assert
        #expect(!alices.contains(L10n.serverAdminTitle()), "\(alices)")
    }

    /// Turning Suspend Account on asks "Suspend Alice's account?" with what she will meet; confirmed, it sends
    /// `PUT …/suspend/@alice` `{"suspended":true}` and the switch changes on the server's acknowledgment.
    @Test func suspendingAsksFirstThenFollowsTheServersAnswer() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.answer(.put, Self.suspendPath, status: 200, body: #"{"suspended":true}"#)
            scene.transport.answer(.get, Self.suspendPath, status: 200, body: #"{"suspended":true}"#, onceStarted: .put, Self.suspendPath)
        }
        let sheet = try await Self.openAdministration(of: open)
        let box = try #require(Self.box(L10n.serverAdminSuspend(), in: sheet))

        // Act
        box.performClick(nil)
        await open.scene.settle { sheet.content.suspend == .shown(isOn: true) }
        let asked = open.scene.prompts.confirmations
        let puts = open.scene.transport.requests(.put, Self.suspendPath).map(\.json)
        await open.close()

        // Assert
        #expect(asked.count == 1)
        #expect(asked.first?.message.contains("Suspend") == true && asked.first?.destructive == true, "\(asked.map(\.message))")
        #expect(asked.first?.detail.contains("read but not send") == true, "\(asked.map(\.detail))")
        #expect(puts == [["suspended": true]])
        #expect(sheet.content.problem == nil)
    }

    /// Cancelling the question sends nothing and the switch stays off.
    @Test func cancellingSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch()
        let sheet = try await Self.openAdministration(of: open)
        open.scene.prompts.confirmation = .cancelled

        // Act
        Self.box(L10n.serverAdminLock(), in: sheet)?.performClick(nil)
        await open.commandsSettled()
        let puts = open.scene.transport.requests(.put, Self.lockPath).count
        let shown = Self.box(L10n.serverAdminLock(), in: sheet).map { $0.state == .on }
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.count == 1)
        #expect(puts == 0)
        #expect(shown == false)
        #expect(sheet.content.lock == .shown(isOn: false))
    }

    /// Losing the path disables both switches in place and restores the current values when it returns.
    @Test func anOpenAdministrationSheetKeepsItsValuesWhileOffline() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await Self.launch(events: events) { scene in
            scene.transport.answer(.get, Self.lockPath, status: 200, body: #"{"locked":true}"#)
        }
        let sheet = try await Self.openAdministration(of: open)

        // Act
        events.goOffline()
        await open.scene.settle { sheet.content.offline }
        let off = Self.box(L10n.serverAdminLock(), in: sheet)
        let offline = (on: off.map { $0.state == .on }, enabled: off?.isEnabled, value: sheet.content.lock)
        let notices = TestViews.descendants(of: sheet.view).compactMap { ($0 as? NSTextField)?.stringValue }
        sheet.onSwitch?(.lock, false)
        events.goOnline()
        await open.scene.settle { !sheet.content.offline }
        let online = Self.box(L10n.serverAdminLock(), in: sheet)?.isEnabled
        let writes = open.scene.transport.requests(.put, Self.lockPath)
        await open.close()

        // Assert
        #expect(offline.on == true && offline.enabled == false && offline.value == .shown(isOn: true))
        #expect(notices.filter { $0 == L10n.serverAdminOffline() }.count == 1)
        #expect(online == true && writes.isEmpty)
    }

    /// The server refuses the lock (403 `M_FORBIDDEN`): the sheet says so and the switch stays off, as the server says.
    @Test func aRefusedLockIsSaid() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.answer(.put, Self.lockPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        let sheet = try await Self.openAdministration(of: open)

        // Act
        Self.box(L10n.serverAdminLock(), in: sheet)?.performClick(nil)
        await open.scene.settle { sheet.content.problem != nil && sheet.content.lock != .reading }
        let content = sheet.content
        await open.close()

        // Assert
        #expect(content.problem == L10n.serverAdminOtherAdministrator(name: UserText(content.person), server: content.server))
        #expect(content.lock == .shown(isOn: false))
    }
    /// Lifting a suspension asks nothing: turning Suspend Account off sends `{"suspended":false}` at once and the switch
    /// shows the server's answer read again.
    @Test func liftingASuspensionSendsAtOnce() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.answer(.get, Self.suspendPath, status: 200, body: #"{"suspended":true}"#)
            scene.transport.answer(.get, Self.lockPath, status: 200, body: #"{"locked":true}"#)
            scene.transport.hold(.put, Self.suspendPath)
        }
        let sheet = try await Self.openAdministration(of: open)

        // Act
        Self.box(L10n.serverAdminSuspend(), in: sheet)?.performClick(nil)
        await open.scene.settle { !open.scene.transport.requests(.put, Self.suspendPath).isEmpty }
        let pending = Self.box(L10n.serverAdminSuspend(), in: sheet)
        let waiting = (on: pending.map { $0.state == .on }, enabled: pending?.isEnabled, value: sheet.content.suspend,
                       otherEnabled: Self.box(L10n.serverAdminLock(), in: sheet)?.isEnabled)
        sheet.onSwitch?(.suspend, false)
        sheet.onSwitch?(.suspend, true)
        open.scene.transport.answerOnce(.put, Self.suspendPath, status: 200, body: #"{"suspended":false}"#)
        await open.scene.settle { sheet.content.suspend == .shown(isOn: false) }
        let puts = open.scene.transport.requests(.put, Self.suspendPath).map(\.json)
        let settled = (suspension: sheet.content.suspend, lock: sheet.content.lock, pending: sheet.content.pendingActions)
        await open.close()

        // Assert
        #expect(waiting.on == true && waiting.enabled == false && waiting.value == .shown(isOn: true))
        #expect(waiting.otherEnabled == true)
        #expect(open.scene.prompts.confirmations.isEmpty, "lifting the suspension asked a question")
        #expect(puts == [["suspended": false]])
        #expect(settled.suspension == .shown(isOn: false) && settled.lock == .shown(isOn: true) && settled.pending.isEmpty)
    }

    /// The server refuses an unlock (403 `M_FORBIDDEN`): asked nothing, the sheet says so and the switch stays on, as the
    /// server says.
    @Test func aRefusedUnlockIsSaidAndTheSwitchStaysOn() async throws {
        // Arrange
        let open = try await Self.launch { scene in
            scene.transport.answer(.get, Self.lockPath, status: 200, body: #"{"locked":true}"#)
            scene.transport.answer(.put, Self.lockPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        let sheet = try await Self.openAdministration(of: open)

        // Act
        Self.box(L10n.serverAdminLock(), in: sheet)?.performClick(nil)
        await open.scene.settle { sheet.content.problem != nil && sheet.content.lock != .reading }
        let content = sheet.content
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.isEmpty, "unlocking asked a question")
        #expect(content.problem == L10n.serverAdminOtherAdministrator(name: UserText(content.person), server: content.server))
        #expect(content.lock == .shown(isOn: true))
    }
}
