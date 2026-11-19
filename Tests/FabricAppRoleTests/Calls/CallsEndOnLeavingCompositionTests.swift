import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricUI
import FabricTestTime
import FabricVoIP
import FabricTestScratchTesting
import Testing

/// A call in progress ends for the other side when the person here quits Fabric or signs the account out: the hang-up is
/// sent while this process still sends for the account, the quit waiting for it at most `AccountCalls.quitHangUpBound`
/// and the sign-out at most `AccountCalls.departureHangUpBound`, before the account is handed over or stops.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsEndOnLeavingCompositionTests {
    /// The prefix of every call event sent into the scene's first room.
    static let callSends = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call."
    /// The prefix of the hang-up's `PUT /send`.
    static let hangUps = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.hangup/"

    /// Launches over a one-to-one room with Alice and places a voice call to her, whose invite the server took: the call
    /// rings at Alice's end.
    static func callingAlice(answering prefixes: [String]) async throws -> OpenWindow {
        // A legacy server whose facts offer Sign Out of All Devices and Deactivate, read before the window opens.
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.16"]}"#)
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: #"{"capabilities":{}}"#)
            scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        }
        let room = open.rooms[0]
        let calls = open.session.calls
        // Each kind of call event gets its own event ID: the store takes a second send answered with an event it
        // already holds as a conflict and sends it again.
        for (index, prefix) in prefixes.enumerated() {
            open.scene.transport.answer(.put, pathPrefix: prefix, status: 200, body: #"{"event_id":"$call-event-\#(index):fabric.test"}"#)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.session.callPeer == .known(room, .user(AppScene.alice)) && open.window.conversation != .none }
        open.window.perform(.startVoiceCall)
        await open.scene.settle { calls.live[room].map { CallPhaseName($0.phase) } == .inviting }
        await open.scene.settle(untilAsync: { calls.signals.followed == 0 })
        return open
    }

    /// Quit (and a log out, restart or shutdown, which quit the same way) during a call hangs it up: the server receives
    /// the call's `m.call.hangup` from this process before the quit ends, so the other side's call ends instead of
    /// ringing on until its invite expires.
    @Test func quitHangsUpTheCallInProgress() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        let before = open.scene.transport.requests(.put, under: Self.hangUps).count

        // Act
        await open.close()
        let hangUps = open.scene.transport.requests(.put, under: Self.hangUps)

        // Assert
        #expect(before == 0)
        #expect(hangUps.count == 1, "\(open.scene.transport.paths.filter { $0.contains("/send/") })")
    }

    /// A hang-up the server does not answer holds Quit no longer than `AccountCalls.quitHangUpBound`: the quit waits that
    /// long on the app's clock with the hang-up on the wire, then hands the account over as any quit does (its own
    /// teardown adds at most the final pass's bound), and the hang-up stays in the account's outbox for the next owner.
    @Test func anUnansweredHangUpHoldsQuitAtMostItsBound() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.callSends + "candidates/"])
        let started = open.scene.time.continuous.now.offset

        // Act
        await open.close()
        let took = open.scene.time.continuous.now.offset - started
        let hangUps = open.scene.transport.requests(.put, under: Self.hangUps).count

        // Assert
        #expect(hangUps == 1)
        #expect(took >= AccountCalls.quitHangUpBound, "\(took)")
        #expect(took <= AccountCalls.quitHangUpBound + .seconds(1), "\(took)")
    }

    /// Sign Out… during a call hangs the call up and sees the hang-up sent before the sign-out begins: the server receives
    /// the `m.call.hangup` before the account's `POST /logout`, while the account still sends.
    @Test func signOutHangsUpTheCallBeforeTheAccountStops() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        open.scene.transport.answer(.post, "/_matrix/client/v3/logout", status: 200, body: "{}")
        let leave = try #require(open.window.processParts?.leaveAccount)
        let account = open.account.key

        // Act
        let left = await open.scene.settled { await leave(account, .signOut) }
        await open.scene.settle { open.composition.signIn != nil }
        let paths = open.scene.transport.paths
        await open.close()
        let hangUp = paths.firstIndex { $0.hasPrefix(Self.hangUps) }
        let logout = paths.firstIndex { $0 == "/_matrix/client/v3/logout" }

        let hangUpFirst: Bool =
            switch (hangUp, logout) {
            case (let hangUp?, let logout?): hangUp < logout
            case (.some, .none): true
            case (.none, _): false
            }

        // Assert
        #expect(left)
        #expect(hangUpFirst, "\(paths)")
    }

    /// The path of Sign Out of All Devices' request.
    static let logoutAll = "/_matrix/client/v3/logout/all"
    /// The path of Deactivate's request.
    static let deactivate = "/_matrix/client/v3/account/deactivate"

    /// Whether the call's hang-up started before the first request to `path` at or after `index` in `paths`.
    static func hangUp(in paths: [String], before path: String, from index: Int = 0) -> Bool {
        guard let hangUp = paths.firstIndex(where: { $0.hasPrefix(hangUps) }),
            let request = paths[index...].firstIndex(of: path)
        else {
            return false
        }
        return hangUp < request
    }

    /// Sign Out of All Devices… during a call: its request needs no authentication, so once the person confirmed, the
    /// call is hung up and the hang-up reaches the server before `POST /logout/all`, which ends this device's session.
    @Test func signOutOfAllDevicesHangsUpBeforeItsRequest() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        open.scene.transport.answer(.post, Self.logoutAll, status: 200, body: "{}")
        let security = open.session.settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.account.key))

        // Act
        _ = await open.scene.settled { await security.signOutEverywhere(consent: consent) }
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(Self.hangUp(in: paths, before: Self.logoutAll), "\(paths)")
    }

    /// Deactivate… during a call: the server asks for the password first, and while it is asked nothing ends the call;
    /// once the person answered, the call is hung up and the hang-up reaches the server before the authenticated
    /// `/account/deactivate`, the one that acts.
    @Test func deactivateHangsUpOnceThePasswordIsAnsweredAndNotBefore() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        let transport = open.scene.transport
        transport.answerOnce(.post, Self.deactivate, status: 401, body: SettingsCompositionTests.passwordChallenge)
        transport.answer(.post, Self.deactivate, status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let settings = open.session.settings
        let security = settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.account.key))
        let departure = open.scene.begin("test.deactivate") { await security.deactivate(erasure: .keepContent, consent: consent) }
        await open.scene.settle { if case .asking = settings.stages.state { true } else { false } }
        let whileAsked = transport.requests(.put, under: Self.hangUps).count
        let first = transport.paths.count

        // Act
        settings.stages.submitPassword("correct horse")
        _ = await open.scene.result(of: departure)
        let paths = transport.paths
        await open.close()

        // Assert
        #expect(whileAsked == 0)
        #expect(Self.hangUp(in: paths, before: Self.deactivate, from: first), "\(paths)")
    }

    /// Deactivate… during a call on an account that signs in through single sign-on (the owner's Google account, no
    /// password): the server asks for single sign-on; Continue in Browser opens the page and ends nothing, since the
    /// person can still close the sheet; once they finished there and clicked Done, the call is hung up and the hang-up
    /// reaches the server before the `/account/deactivate` that acts.
    @Test func deactivateThroughSingleSignOnHangsUpAtDoneAndNotAtContinueInBrowser() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        let transport = open.scene.transport
        transport.answerOnce(.post, Self.deactivate, status: 401, body: Self.singleSignOnChallenge)
        transport.answer(.post, Self.deactivate, status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let settings = open.session.settings
        let security = settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.account.key))
        let departure = open.scene.begin("test.deactivate") { await security.deactivate(erasure: .keepContent, consent: consent) }
        await open.scene.settle { if case .asking = settings.stages.state { true } else { false } }

        // Act
        settings.stages.openBrowserPage()
        await open.scene.settle { if case .asking(let request) = settings.stages.state, case .opened = request.browser { true } else { false } }
        let afterContinue = transport.requests(.put, under: Self.hangUps).count
        let live = open.session.calls.live[open.rooms[0]] != nil
        let first = transport.paths.count
        settings.stages.finishBrowserStep()
        _ = await open.scene.result(of: departure)
        let paths = transport.paths
        await open.close()

        // Assert
        #expect(afterContinue == 0)
        #expect(live)
        #expect(Self.hangUp(in: paths, before: Self.deactivate, from: first), "\(paths)")
    }

    /// A server that offers only single sign-on for confirming it is you (Matrix's interactive authentication).
    static let singleSignOnChallenge = #"{"flows":[{"stages":["m.login.sso"]}],"params":{},"session":"uia-sso-session"}"#

    /// Deactivate… cancelled at the password stage ends nothing: no hang-up is sent and the call goes on.
    @Test func deactivateCancelledAtThePasswordLeavesTheCall() async throws {
        // Arrange
        let open = try await Self.callingAlice(answering: [Self.callSends + "invite/", Self.hangUps])
        let transport = open.scene.transport
        transport.answer(.post, Self.deactivate, status: 401, body: SettingsCompositionTests.passwordChallenge)
        let settings = open.session.settings
        let security = settings.accountSecurity
        let calls = open.session.calls
        let room = open.rooms[0]
        let consent = DestructiveConsent(confirming: .account(open.account.key))
        let departure = open.scene.begin("test.deactivate") { await security.deactivate(erasure: .keepContent, consent: consent) }
        await open.scene.settle { if case .asking = settings.stages.state { true } else { false } }

        // Act
        settings.stages.cancel()
        _ = await open.scene.result(of: departure)
        let hangUps = transport.requests(.put, under: Self.hangUps).count
        let live = calls.live[room] != nil
        await open.close()

        // Assert
        #expect(hangUps == 0)
        #expect(live)
    }
}
