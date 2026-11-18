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

/// A device sign-out never leaves the account's security actions waiting behind it (the fourth audit's A5): on the
/// app's clock, a sign-out whose password prompt stays open past its 60-second limit is still the person's to answer,
/// and one whose server has not answered past that limit goes on, says so, and can be stopped for real. Afterwards a
/// second sign-out, a device rename and a password change each reach the server. Before, the limit cancelled the
/// follow while the operation waited at its prompt or for its server, the operation stayed parked at the head of the
/// account-security lane with nobody to answer it, every later one waited behind it for good, and the pane said "It may
/// still go through".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutNeverBlocksCompositionTests {
    /// The password prompt is held open five times the limit: the sign-out still waits for the person, with no line
    /// saying it may still go through. Cancel in the sheet ends it, and the next sign-out, rename and password change go.
    @Test func aPromptHeldOpenPastTheLimitStaysTheirsAndTheNextActionsGo() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let deletes = ParkedAuthenticationCompositionTests.deleteDevicesPath
        transport.answer(.post, deletes, status: 200, body: "{}")
        transport.answerOnce(.post, deletes, status: 401, body: SettingsCompositionTests.passwordChallenge)
        let sessions = try await ParkedAuthenticationCompositionTests.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [ParkedAuthenticationCompositionTests.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { SettingsCompositionTests.showsStageSheet(open.window.form, of: stages) }

        // Act
        await open.scene.time.advance(by: SessionsModel.limit * 5)
        await open.scene.settle { open.scene.transport.answersInFlight == 0 }
        let whilePrompting = (sessions.state.activity, sessions.state.notice, SettingsCompositionTests.showsStageSheet(open.window.form, of: stages))
        stages.cancel()
        await open.scene.settle { sessions.state.notice != nil }
        let cancelled = sessions.state.notice
        let next = try await Self.nextActions(in: open, sessions: sessions)
        await open.close()

        // Assert
        #expect(whilePrompting.0 == .signingOut([ParkedAuthenticationCompositionTests.oldDevice]))
        #expect(whilePrompting.1 == nil)
        #expect(whilePrompting.2)
        #expect(cancelled == .cancelled)
        #expect(next == NextActions.allWent)
    }

    /// The server holds the sign-out's request past the limit: the pane says it still waits and offers Stop Sign-Out,
    /// never "It may still go through". Stop is pressed while the request is on its way, so it cannot be withdrawn; when
    /// the server then asks for the password, Fabric answers Cancel itself (no sheet comes up), the sign-out ends for
    /// real, the pane says nothing was changed, and the next sign-out, rename and password change go.
    @Test func aSignOutPastItsLimitCanBeStoppedForRealAndTheNextActionsGo() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let deletes = ParkedAuthenticationCompositionTests.deleteDevicesPath
        transport.answer(.post, deletes, status: 200, body: "{}")
        transport.hold(.post, deletes)
        let sessions = try await ParkedAuthenticationCompositionTests.sessions(of: open)
        let sheetsBefore = open.window.statistics.authenticationSheets
        sessions.requestSignOut(of: [ParkedAuthenticationCompositionTests.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { transport.count(.post, deletes) >= 1 }
        let lead = try #require(await open.scene.waitForSleeper(labelled: "form.attemptDeadline"))

        // Act
        await open.scene.time.advance(by: lead)
        await open.scene.settle { sessions.state.notice == .signOutStillWaiting }
        let pastLimit = (sessions.state.activity, sessions.state.notice)
        sessions.stopSignOut()
        let stopping = sessions.state.notice
        transport.answerOnce(.post, deletes, status: 401, body: SettingsCompositionTests.passwordChallenge)
        await open.scene.settle { sessions.state.activity == .idle }
        let stopped = sessions.state.notice
        let sheets = open.window.statistics.authenticationSheets - sheetsBefore
        let authenticated = transport.requests(.post, deletes).filter { ParkedAuthenticationCompositionTests.auth(of: $0) != nil }.count
        transport.answerOnce(.post, deletes, status: 200, body: "{}")
        let next = try await Self.nextActions(in: open, sessions: sessions)
        await open.close()

        // Assert
        #expect(lead == SessionsModel.limit)
        #expect(pastLimit.0 == .signingOut([ParkedAuthenticationCompositionTests.oldDevice]))
        #expect(pastLimit.1 == .signOutStillWaiting)
        #expect(stopping == .signOutStopping)
        #expect(stopped == .signOutStopped)
        #expect(sheets == 0)
        #expect(authenticated == 0, "the stopped sign-out answered its server's challenge")
        #expect(next == NextActions.allWent)
    }

    /// An account operation whose follow is cancelled while it waits at its password prompt (a form's limit, a form
    /// closing; here a password change) is given up in the owner: its run ends cancelled, nothing answers the server's
    /// challenge, and the next sign-out, rename and password change go. Before, the operation stayed parked at the head
    /// of the account-security lane and every later one waited behind it.
    @Test func anOperationNobodyFollowsAtItsPromptIsGivenUp() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let passwordPath = "/_matrix/client/v3/account/password"
        transport.answerOnce(.post, passwordPath, status: 401, body: SettingsCompositionTests.passwordChallenge)
        transport.answer(.post, ParkedAuthenticationCompositionTests.deleteDevicesPath, status: 200, body: "{}")
        let sessions = try await ParkedAuthenticationCompositionTests.sessions(of: open)
        let stages = open.session.settings.stages
        let surface = open.session.surface
        let operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        let operation = ChangePasswordOperation(newPassword: try StrongPassword("N3w-Passw0rd!"), otherSessions: .keep)
        let run = open.scene.time.activity.root("test.changePassword") { await operations.run(operation, responder: stages.responder(for: .changePassword)) }
        await open.scene.settle { if case .asking = stages.state { true } else { false } }

        // Act
        run.cancel()
        stages.cancel()
        let end = await open.scene.settled { await run.value }
        let authenticated = transport.requests(.post, passwordPath).filter { ParkedAuthenticationCompositionTests.auth(of: $0) != nil }.count
        transport.answer(.post, passwordPath, status: 200, body: "{}")
        let next = try await Self.nextActions(in: open, sessions: sessions, passwordsBefore: 1)
        await open.close()

        // Assert
        #expect(end == .ended(.cancelled))
        #expect(authenticated == 0)
        #expect(next == NextActions.allWent)
    }

    /// Runs a second sign-out, a rename of this Mac and a password change, each to its end, and says which reached the
    /// server and ended as it should.
    static func nextActions(in open: OpenWindow, sessions: SessionsModel, passwordsBefore: Int = 0) async throws -> NextActions {
        let transport = open.scene.transport
        let deletes = ParkedAuthenticationCompositionTests.deleteDevicesPath
        let deletesBefore = transport.count(.post, deletes)
        let devices = "/_matrix/client/v3/devices"
        transport.answer(.get, devices, status: 200, body: SettingsCompositionTests.devices(["APPROLEDEV", "OLDLAPTOP"]))
        transport.answer(.get, devices, status: 200, body: SettingsCompositionTests.devices(["APPROLEDEV"]), onceStarted: .post, deletes)
        sessions.load()
        await open.scene.settle { sessions.state.listing.devices == ["APPROLEDEV", "OLDLAPTOP"] }
        sessions.requestSignOut(of: [ParkedAuthenticationCompositionTests.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { sessions.state.activity == .idle && sessions.state.notice != nil }
        let signedOut = sessions.state.notice == .signedOut(count: 1) && transport.count(.post, deletes) == deletesBefore + 1
        let renamePath = "/_matrix/client/v3/devices/APPROLEDEV"
        transport.answer(.put, renamePath, status: 200, body: "{}")
        transport.answer(.get, renamePath, status: 200, body: #"{"device_id":"APPROLEDEV","display_name":"Work Mac"}"#)
        await open.scene.settle { sessions.state.listing != .loading }
        sessions.rename(try DeviceId("APPROLEDEV"), to: "Work Mac")
        await open.scene.settle { sessions.state.activity == .idle && sessions.state.notice != nil }
        let renamed = sessions.state.notice == .renamed && transport.count(.put, renamePath) == 1
        transport.answer(.post, "/_matrix/client/v3/account/password", status: 200, body: "{}")
        let security = open.session.settings.accountSecurity
        let password = await open.scene.settled { await security.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep) }
        let changed = password == .changed && transport.count(.post, "/_matrix/client/v3/account/password") == passwordsBefore + 1
        return NextActions(signedOut: signedOut, renamed: renamed, passwordChanged: changed)
    }
}

/// Which of the actions started after the stopped or cancelled sign-out reached the server and ended as they should.
struct NextActions: Equatable {
    /// The second sign-out.
    let signedOut: Bool
    /// The rename.
    let renamed: Bool
    /// The password change.
    let passwordChanged: Bool

    /// Every one of them.
    static let allWent = NextActions(signedOut: true, renamed: true, passwordChanged: true)
}
