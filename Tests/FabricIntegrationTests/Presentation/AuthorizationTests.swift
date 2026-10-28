import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-T19: the one permission governs posting (PN 1.8.1). Only `authorized` adds first presents; under
/// `notDetermined`, `denied` and `alertsOff` a never-added row is rejected once it has waited 120 s of awake time
/// (at once when inherited) while removals continue; a grant releases only decisions made since; and the monitor
/// requests the permission by its role's rule (R2-NOTIFICATIONS-09, R3-NOTIFICATIONS-04).
@Suite(.scratchDirectory, .scenarioAudit)
struct AuthorizationTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// Under each state that does not allow posting: a fresh row waits, a withdrawn delivered row is removed, a
    /// delivered row stays, the fresh row is rejected after 120 s of awake time, and an inherited row at once.
    @Test(arguments: [PresenterAuthorization.notDetermined, .denied, .alertsOff])
    func authorizationStatesGovernPosting(state: PresenterAuthorization) async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$read", from: Self.bob, "read"), .text("$kept", from: Self.bob, "kept")])
        try await fixture.reconciler.pass()
        let kept = try await fixture.identifier(of: try EventId("$kept"), in: Self.room)
        let read = try await fixture.identifier(of: try EventId("$read"), in: Self.room)
        try fixture.center.setAuthorization(state)
        await fixture.time.advance(by: AuthorizationMonitor.passReadInterval)
        try await fixture.sync(Self.room, [.text("$fresh", from: Self.bob, "fresh")])
        try await fixture.receipt(Self.room, at: try EventId("$read"))
        let fresh = try await fixture.identifier(of: try EventId("$fresh"), in: Self.room)

        // Act
        let waiting = try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(119))
        let stillWaiting = try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(2))
        let rejecting = try await fixture.reconciler.pass()
        try await fixture.sync(Self.room, [.text("$inherited", from: Self.bob, "inherited")])
        let inherited = try await fixture.identifier(of: try EventId("$inherited"), in: Self.room)
        let next = try await fixture.reopened()
        let atOnce = try await next.reconciler.pass()
        let center = try next.center.state()

        // Assert
        #expect(waiting.added.isEmpty)
        #expect(waiting.plan?.waiting == [fresh])
        #expect(waiting.plan?.removals.contains(read) == true)
        #expect(waiting.next == .at(.seconds(121)))
        #expect(stillWaiting.plan?.rejections.isEmpty == true)
        #expect(rejecting.plan?.rejections == [PresentedRejection(identifier: fresh, reason: .notAuthorized)])
        #expect(atOnce.plan?.rejections == [PresentedRejection(identifier: inherited, reason: .notAuthorized)])
        #expect(center.isDelivered(kept))
        #expect(!center.isDelivered(read))
        #expect(center.adds(of: fresh).isEmpty)
        #expect(try await next.row(fresh)?.reason == .notAuthorized)
        await next.release()
    }

    /// A grant 60 s after the first decision under `notDetermined` adds the waiting row with its sound.
    @Test func grantSixtySecondsAfterTheFirstDecisionAddsItWithItsSound() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try fixture.center.setAuthorization(.notDetermined)
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(60))
        try fixture.center.setAuthorization(.authorized)
        await fixture.time.advance(by: .seconds(1))

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(outcome.added.map(\.identifier) == [identifier])
        #expect(outcome.added.first?.sound == .standard)
        #expect(outcome.added.first?.interruption == .active)
        #expect(try await fixture.row(identifier)?.state == .delivered)
        await fixture.release()
    }

    /// A grant after two days of `notDetermined` and 300 decisions adds only the decision made after the grant.
    @Test func grantAfterTwoDaysAddsOnlyDecisionsMadeAfterTheGrant() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try fixture.center.setAuthorization(.notDetermined)
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, (1...300).map { .text("$m\($0)", from: Self.bob, "message \($0)") })
        try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(2 * 24 * 3_600))
        try await fixture.reconciler.pass()
        try fixture.center.setAuthorization(.authorized)
        await fixture.time.advance(by: .seconds(1))
        try await fixture.sync(Self.room, [.text("$after", from: Self.bob, "after the grant")])
        let after = try await fixture.identifier(of: try EventId("$after"), in: Self.room)

        // Act
        let outcome = try await fixture.reconciler.pass()
        let rows = try await fixture.presented()

        // Assert
        #expect(outcome.added.map(\.identifier) == [after])
        #expect(try fixture.center.state().adds.map(\.request.identifier) == [after])
        #expect(rows.filter { $0.row.state == .rejected }.count == 300)
        await fixture.release()
    }

    /// The interface role requests at every activation that reads `notDetermined` and never on other triggers.
    @Test func interfaceRoleRequestsAtEachActivationReadingNotDetermined() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        try center.setAuthorization(.notDetermined)
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "app")
        await presenter.answerRequests(with: .fail)
        let monitor = AuthorizationMonitor(presenter: presenter, role: .interface, presence: PosterIdle(), time: TestTimeSource().timeSource, sink: nil)

        // Act
        for trigger in [AuthorizationTrigger.processStart, .wake, .safetyPass, .activation, .presenterError, .activation] {
            await monitor.read(trigger)
            await monitor.performDueRequest()
        }

        // Assert
        #expect(await presenter.requestCount == 2)
        #expect(try center.state().requests == 2)
    }

    /// The headless role requests once per instance, only while the user is present, and a new instance requests
    /// again; an answered request leaves the shared permission for the other role.
    @Test func headlessRoleRequestsOncePerInstanceWhileTheUserIsPresent() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        try center.setAuthorization(.notDetermined)
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "agent")
        await presenter.answerRequests(with: .fail)
        let idle = PosterIdle()
        idle.set(.seconds(301))
        let first = AuthorizationMonitor(presenter: presenter, role: .headless, presence: idle, time: TestTimeSource().timeSource, sink: nil)
        let second = AuthorizationMonitor(presenter: presenter, role: .headless, presence: idle, time: TestTimeSource().timeSource, sink: nil)
        let app = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "app")

        // Act
        await first.read(.processStart)
        await first.performDueRequest()
        let whileAway = await presenter.requestCount
        idle.set(.seconds(10))
        for trigger in [AuthorizationTrigger.wake, .safetyPass, .activation, .presenterError] {
            await first.read(trigger)
            await first.performDueRequest()
        }
        await presenter.answerRequests(with: .allow)
        await second.read(.processStart)
        await second.performDueRequest()
        let shared = await app.authorization()

        // Assert
        #expect(whileAway == 0)
        #expect(await first.requestCount == 1)
        #expect(await second.requestCount == 1)
        #expect(await presenter.requestCount == 2)
        #expect(shared == .authorized)
    }
}
