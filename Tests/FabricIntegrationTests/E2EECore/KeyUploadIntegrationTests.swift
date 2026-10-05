import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// One-time and fallback key publication against tuwunel (C36; EI 1.13, 4.2 "one-time and fallback keys"):
/// tuwunel stores and hands out the keys (T1, T2), nio establishes sessions from them, and the fault proxy in
/// front of Fabric strips what servers may omit.
@Suite(.scratchDirectory)
struct KeyUploadIntegrationTests {
    /// A process killed after tuwunel accepted the first key upload but before the response was recorded
    /// resumes with the same key IDs: the second owner sends byte-identical bytes, tuwunel skips the IDs it
    /// already stores (T1), the authoritative count is 50 rather than 100, and a key claimed by another user
    /// is one of the IDs Fabric holds the private half of. Level L1 (tuwunel).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func otkUploadResumesWithSameKeyIdsAfterKill() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            scenario.sender.holdNext(.uploadKeys)
            try await scenario.device.run(untilSignalled: scenario.sender.held)
            let uploadingAfterKill = try await KeyInspection.ids(.oneTime, .uploading, in: scenario.device.store)
            let carol = try await scenario.register("carol")

            // Act
            try await scenario.device.settle()
            let claimed = try await scenario.claimAliceKey(as: carol)

            // Assert
            let bodies = scenario.sender.requests(.uploadKeys).map(\.body)
            let published = try await KeyInspection.ids(.oneTime, .published, in: scenario.device.store)
            #expect(bodies.count == 2)
            #expect(bodies.first == bodies.last)
            #expect(uploadingAfterKill.count == 50)
            #expect(published == uploadingAfterKill)
            #expect(try KeyInspection.ids(inUploadBody: bodies.first ?? []).count == 51)
            guard case .found(let report) = try await KeyInspection.report(in: scenario.device.store) else {
                Issue.record("no authoritative count was recorded")
                return
            }
            #expect(report.signedCount == 50)
            guard case .key(let id, _, false) = claimed else {
                Issue.record("carol's claim returned \(claimed)")
                return
            }
            #expect(uploadingAfterKill.contains(id.replacingOccurrences(of: "signed_curve25519:", with: "")))
        }
    }
}

/// Exhaustion of one-time keys (C36) with nio as the sender.
extension KeyUploadIntegrationTests {
    /// Another user claims all 50 one-time keys, so tuwunel hands out the fallback key next; nio, establishing
    /// its session after that, gets the fallback key, and Fabric still decrypts its room key and, with it,
    /// nio's room message. The fallback private key survives the pre-key message, the server's report that it
    /// was used publishes a new fallback key with new one-time keys, and the used one stays as the superseded
    /// key for late pre-key messages. Levels L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func exhaustingOneTimeKeysThenFallbackStillDecrypts() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            try await scenario.device.settle()
            let carol = try await scenario.register("carol")
            let bob = try await scenario.register("bob")
            var claims: [ClaimedByPeer] = []
            for _ in 0..<51 {
                claims.append(try await scenario.claimAliceKey(as: carol))
            }
            let fallbackBefore = try await KeyInspection.ids(.fallback, .published, in: scenario.device.store)
            let nio = try await scenario.nio(bob)
            let room = try await nio.createRoom(name: "fallback", encryption: .encrypted, invite: [scenario.alice.userID])
            try await scenario.joinAsAlice(room)
            try await nio.syncOnce()
            try await nio.sendText("sent over the fallback key", to: room)

            // Act
            let application = try await scenario.device.sync()
            let bodies = try await RoomDecryption.bodies(of: room, in: application.body, store: scenario.device.store)
            try await scenario.device.settle()

            // Assert
            await nio.stop()
            let oneTimeClaims = claims.prefix(50).compactMap { claim -> String? in
                guard case .key(let id, _, false) = claim else { return nil }
                return id
            }
            #expect(Set(oneTimeClaims).count == 50)
            guard case .key(let fallbackID, _, true) = claims.last else {
                Issue.record("the 51st claim returned \(String(describing: claims.last))")
                return
            }
            #expect(fallbackBefore.map { "signed_curve25519:\($0)" } == [fallbackID])
            #expect(application.summary.decrypted == 1)
            #expect(application.summary.roomKeys == 1)
            #expect(bodies == ["sent over the fallback key"])
            #expect(try await KeyInspection.ids(.fallback, .superseded, in: scenario.device.store) == fallbackBefore)
            let fallbackAfter = try await KeyInspection.ids(.fallback, .published, in: scenario.device.store)
            #expect(fallbackAfter.count == 1)
            #expect(fallbackAfter != fallbackBefore)
            #expect(try await KeyInspection.ids(.oneTime, .published, in: scenario.device.store).count == 100)
        }
    }
}

/// Omitted one-time key counts (C36, S1).
extension KeyUploadIntegrationTests {
    /// The proxy strips `device_one_time_keys_count` from every `/sync` response, which the spec allows
    /// when all counts are zero: five such responses in a row produce exactly one empty confirmation upload,
    /// not one per response and not a regenerated batch; once a response reports counts again the streak
    /// ends, and the next streak of three stripped responses asks once more. Level L1 (tuwunel through the
    /// fault proxy).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func omittedOtkCountTriggersOneConfirmationNotAStorm() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            try await scenario.device.settle()
            let syncs = ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$")
            let stripping = try await scenario.proxy.addRule(syncs, .rewrite([.delete(path: "device_one_time_keys_count")]))

            // Act
            for _ in 0..<5 {
                try await scenario.device.sync()
                try await scenario.device.settle()
            }
            let afterFirstStreak = scenario.sender.requests(.uploadKeys).count
            try await scenario.proxy.removeRule(stripping)
            try await scenario.device.sync()
            try await scenario.device.settle()
            _ = try await scenario.proxy.addRule(syncs, .rewrite([.delete(path: "device_one_time_keys_count")]))
            for _ in 0..<3 {
                try await scenario.device.sync()
                try await scenario.device.settle()
            }

            // Assert
            let bodies = scenario.sender.requests(.uploadKeys).map { String(decoding: $0.body, as: UTF8.self) }
            #expect(afterFirstStreak == 2)
            #expect(bodies.count == 3)
            #expect(Array(bodies.dropFirst()) == ["{}", "{}"])
            #expect(try KeyInspection.ids(inUploadBody: scenario.sender.requests(.uploadKeys).first?.body ?? []).count == 51)
            guard case .found(let report) = try await KeyInspection.report(in: scenario.device.store) else {
                Issue.record("no authoritative count was recorded")
                return
            }
            #expect(report.signedCount == 50)
            #expect(report.source == .uploadResponse)
            #expect(report.confirmation == .requested)
        }
    }
}
