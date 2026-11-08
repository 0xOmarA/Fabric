import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The ledger's alert sources (PN 1.7.3): `responseNotSent` from notification replies that park or fail and
/// `verificationRequest` from requested flows, each withdrawn by its rule, derived from committed rows only.
@Suite(.scratchDirectory)
struct AlertSourcesTests {
    /// The peer.
    static let bob = try! UserId("@bob:example.org")
    /// The user's other device.
    static let otherDevice = try! DeviceId("OTHERDEV")
    /// Bob's device.
    static let bobDevice = try! DeviceId("BOBDEV")
    /// The rooms, one per reply so no parked reply holds another's lane.
    static let rooms = (1...5).map { try! RoomId("!room\($0):example.org") }
    /// The homeserver's time when the scenario starts.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)
    /// The notification a reply answers.
    static let notification = try! NotificationIdentifier("fab1.0123456789abcdef0123456789abcdef.00000000.e.1.1.0")

    /// A store whose alerts the writer derived after every commit and a store whose alerts only a rebuild derives at
    /// the end show the same alerts with the same texts for one history of replies and flows (parks, a refusal, a
    /// UI send, retries, a cancel, flows leaving `requested`, an expiry on the homeserver clock), and the audit finds
    /// the incremental store equal to its rebuild after every commit.
    @Test func alertsAreDerivedFromCommittedRowsOnly() async throws {
        // Arrange
        let incremental = try await AlertFixture.make(.registered)
        let rebuilt = try await AlertFixture.make(.notRegistered)

        // Act
        let keys = try await Self.play(incremental)
        let rebuiltKeys = try await Self.play(rebuilt)
        try await rebuilt.rebuildAlerts()
        var incrementalViews: [AlertView] = []
        var rebuiltViews: [AlertView] = []
        for key in keys.all {
            incrementalViews.append(try await incremental.view(key))
        }
        for key in rebuiltKeys.all {
            rebuiltViews.append(try await rebuilt.view(key))
        }
        let finalAudit = try await rebuilt.auditMismatches()
        let shownIncrementally = incrementalViews.map { $0.state == .shown ? $0 : nil }
        let shownAfterRebuild = rebuiltViews.map { $0.state == .shown ? $0 : nil }
        await incremental.release()
        await rebuilt.release()

        // Assert
        #expect(Array(keys.audits.joined()) == [])
        #expect(finalAudit.isEmpty)
        #expect(shownIncrementally == shownAfterRebuild)
        #expect(
            incrementalViews == [
                AlertView(state: .withdrawn, live: []), AlertView(state: .withdrawn, live: []), AlertView(state: nil, live: []),
                AlertView(state: .shown, live: [.responseNotSent(room: RoomLabel(.roomId(Self.rooms[3])), reason: .signedOut)]),
                AlertView(state: .withdrawn, live: []), AlertView(state: .withdrawn, live: []),
                AlertView(state: .shown, live: [.verificationRequest(account: AccountLabel(user: AlertFixture.me), requester: .user(.userId(Self.bob)), supportedMethod: true)]),
                AlertView(state: nil, live: []),
            ])
        #expect(rebuiltViews.map(\.state) == [nil, nil, nil, .shown, nil, nil, .shown, nil])
    }

    /// A reply whose alert the user dismissed is not announced again while it waits, neither by another send's
    /// commit nor by parking again after a retry.
    @Test func dismissedReplyAlertStaysDismissedWhileTheReplyWaits() async throws {
        // Arrange
        let fixture = try await AlertFixture.make()
        try await fixture.intern(Self.rooms)
        let reply = try await fixture.reply(in: Self.rooms[0], from: .notificationResponse(Self.notification), .park(.blockedByPolicy))
        let first = try #require(try await fixture.presented(.intent(reply)).first)
        try await fixture.dismiss(first)

        // Act
        try await fixture.reply(in: Self.rooms[1], from: .ui, .park(.blockedByPolicy))
        try await fixture.retry(reply, .park(.blockedByPolicy))
        let view = try await fixture.view(.intent(reply))
        let rows = try await fixture.presented(.intent(reply))
        await fixture.release()

        // Assert
        #expect(view == AlertView(state: .dismissed, live: []))
        #expect(rows.map(\.state) == [.dismissed])
    }

    /// A request already past its `expiresAt` on the homeserver clock is never presented; a request whose alert the
    /// expiry deadline withdrew, before EI committed the flow's timeout, is not presented again by a later commit.
    @Test func expiredRequestsAreNotPresentedAgain() async throws {
        // Arrange
        let fixture = try await AlertFixture.make()
        fixture.homeserver.set(Self.start.advanced(by: .seconds(120)))
        let stale = TestFlow.request("stale", from: Self.bob, device: Self.bobDevice, expiresAt: Self.start.advanced(by: .seconds(60)))
        let fresh = TestFlow.request("fresh", from: Self.bob, device: Self.bobDevice, expiresAt: Self.start.advanced(by: .seconds(600)))

        // Act
        try await fixture.flow(stale)
        try await fixture.flow(fresh)
        let ledger = fixture.ledger
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try ledger.deadlinesDue([.alertExpiry(.verificationFlow("fresh"))], in: &txn)
        }
        try await fixture.flow(fresh)
        let staleRows = try await fixture.presented(.verificationFlow("stale"))
        let freshRows = try await fixture.presented(.verificationFlow("fresh"))
        let freshView = try await fixture.view(.verificationFlow("fresh"))
        await fixture.release()

        // Assert
        #expect(staleRows.isEmpty)
        #expect(freshRows.map(\.state) == [.withdrawn])
        #expect(freshView == AlertView(state: .withdrawn, live: []))
    }

    /// The history both stores of the rebuild test commit; returns the alert keys in a fixed order and, for the
    /// incremental store, the audit after every step.
    private static func play(_ fixture: AlertFixture) async throws -> PlayedKeys {
        var audits: [[ProjectionName]] = []
        let response = CommandOrigin.notificationResponse(notification)
        fixture.homeserver.set(start)
        try await fixture.intern(rooms)
        let parked = try await fixture.reply(in: rooms[0], from: response, .park(.blockedByPolicy))
        audits.append(try await fixture.auditMismatches())
        let refused = try await fixture.reply(in: rooms[1], from: response, .refuse)
        audits.append(try await fixture.auditMismatches())
        let typed = try await fixture.reply(in: rooms[2], from: .ui, .park(.blockedByPolicy))
        let signedOut = try await fixture.reply(in: rooms[3], from: response, .park(.signedOut))
        audits.append(try await fixture.auditMismatches())
        let own = TestFlow.request("own", from: AlertFixture.me, device: otherDevice, expiresAt: start.advanced(by: .seconds(600)))
        let short = TestFlow.request("short", from: bob, device: bobDevice, expiresAt: start.advanced(by: .seconds(60)))
        let inRoom = TestFlow.request("$inroom", from: bob, device: bobDevice, transport: .inRoom(rooms[4]), expiresAt: start.advanced(by: .seconds(600)))
        let outgoing = TestFlow.request("outgoing", from: bob, device: bobDevice, expiresAt: start.advanced(by: .seconds(600))).initiatedHere()
        for flow in [own, short, inRoom, outgoing] {
            try await fixture.flow(flow)
            audits.append(try await fixture.auditMismatches())
        }
        try await fixture.retry(parked, .send)
        audits.append(try await fixture.auditMismatches())
        try await fixture.cancel(refused)
        audits.append(try await fixture.auditMismatches())
        try await fixture.retry(signedOut, .park(.signedOut))
        audits.append(try await fixture.auditMismatches())
        try await fixture.flow(own.with(.done(.timedOut)))
        audits.append(try await fixture.auditMismatches())
        fixture.homeserver.set(start.advanced(by: .seconds(120)))
        try await fixture.flow(outgoing)
        audits.append(try await fixture.auditMismatches())
        return PlayedKeys(
            all: [
                .intent(parked), .intent(refused), .intent(typed), .intent(signedOut), .verificationFlow("own"), .verificationFlow("short"),
                .verificationFlow("$inroom"), .verificationFlow("outgoing"),
            ], audits: audits)
    }
}

/// The keys of one played history and the audits taken along it.
private struct PlayedKeys {
    /// The alert keys, in the order the test reads them.
    let all: [AlertKey]
    /// The audit's mismatching projections after each step.
    let audits: [[ProjectionName]]
}
