import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// An upgrade the server answered for another user or another device (EI 1.36 step 3; DC 9.10 "carryHeld"), through the
/// proxy's `upgrade_answer` emulation over tuwunel (weaker oracle: tuwunel cannot upgrade a guest, EI T7).
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestUpgradeElsewhereIntegrationTests {
    /// Answered for another user, the answer is added as a separate account and the guest is unchanged; answered for
    /// another device, a new account becomes `active` in the compare-and-set that retires the guest `replacedAtUpgrade`,
    /// so the registry never ends with two ownable rows of the user, and `carryHeld` publishes the guest's held read
    /// position in its room once, at the newest position, which tuwunel accepts.
    @Test func upgradeAnsweredForAnotherUserOrDeviceIsNotAppliedInPlace() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let first = try await GuestRun.start(scenario)
            let second = try await first.another()
            let room = try await GuestRooms.joinOne(second, member: member)
            let newest = try await GuestRooms.send("read me", in: room, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([newest], of: second)
            try await GuestPositions.markRead(newest, in: room, run: second)
            _ = try await GuestPositions.waitForOutbox(count: 1, of: second)
            let responder = UpgradeResponder(token: scenario.instance.registrationToken)

            // Act
            try await scenario.proxy.emulateGuestUpgrade(.anotherUser, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let separate = await first.upgrade.attempt(first.account, password: Passphrase("chosen-pw"), responder: responder)
            let firstAfter = try await first.current()
            try await scenario.proxy.emulateGuestUpgrade(.anotherDevice, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let mark = try await scenario.proxy.logMark()
            let moved = await second.upgrade.attempt(second.account, password: Passphrase("chosen-pw"), responder: responder)
            let receipts = try await GuestPositions.waitForReceipts(count: 1, since: mark, in: scenario)
            let rows = try await scenario.registry.accounts()
            await first.stop()

            // Assert
            #expect(Self.isSeparate(separate), "\(separate)")
            #expect(firstAfter.access == .guest)
            #expect(firstAfter.stage == .active)
            #expect(Self.isNewDevice(moved), "\(moved)")
            let replacing = rows.first { $0.replaces == .replacing(second.account) }
            #expect(replacing?.stage == .active)
            #expect(replacing?.access == .member)
            #expect(replacing?.deviceId != second.row.deviceId)
            #expect(rows.first { $0.key == second.account }?.stage == .retired(.replacedAtUpgrade))
            #expect(rows.filter { $0.userId == second.row.userId && Self.isOwnable($0) }.count == 1)
            #expect(receipts.compactMap { $0.path.removingPercentEncoding } == ["/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(newest.rawValue)"])
            #expect(receipts.allSatisfy { $0.status == 200 })
        }
    }

    /// Whether `outcome` added a separate account.
    private static func isSeparate(_ outcome: GuestUpgradeOutcome) -> Bool {
        if case .separateAccount = outcome {
            return true
        }
        return false
    }

    /// Whether `outcome` moved the account onto a new device.
    private static func isNewDevice(_ outcome: GuestUpgradeOutcome) -> Bool {
        if case .upgradedOnNewDevice = outcome {
            return true
        }
        return false
    }

    /// Whether `row` can be owned.
    private static func isOwnable(_ row: RegisteredAccount) -> Bool {
        switch row.stage {
        case .active, .softLoggedOut: true
        case .creating, .loggingOut, .retired, .unknown: false
        }
    }
}
