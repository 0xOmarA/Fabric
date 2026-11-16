import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A refused key upload, through the app as it ships against tuwunel and Synapse, with Bob a nio client writing to the
/// Mac (EI 1.13). The Mac's first `/keys/upload`, which carries its device keys, is answered 400 once by the Mac's
/// listener; the server never stores the Mac's keys, so nobody can write to it until a later upload goes through. Before,
/// the refusal stopped key upkeep for good and Bob's message stayed unreadable on the Mac.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RefusedKeyUploadCapabilityTests {
    /// Path of the key upload.
    static let upload = ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/upload$")

    /// The Mac's first key upload is refused; Bob's nio does not know the Mac's device. A minute later on the app's
    /// clock the Mac publishes a new batch by itself, Bob's nio finds the device, and the message Bob then writes shows on
    /// the Mac as he wrote it.
    @Test(arguments: HomeserverKind.allCases) func aMacWhoseFirstKeyUploadWasRefusedStillReadsWhatItIsSent(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let refusal = ReplacementResponse(status: 400, body: .json(["errcode": "M_INVALID_PARAM", "error": "refused by the test"]))
            _ = try await app.listener.addRule(Self.upload, .replace(refusal, forward: .never), times: 1)
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            let mac = try app.device
            try await app.settle("the first key upload refused", untilAsync: {
                ((try? await app.listener.finishedLog(since: mark) { $0.path.contains("/keys/upload") }) ?? []).contains { $0.status == 400 }
            })
            let knownAfterRefusal = try await bob.track(alice.userID)

            // Act
            try await app.advanceToDeadlines("the Mac's keys stored", limit: .seconds(120), until: {
                ((try? await app.listener.finishedLog(since: mark) { $0.path.contains("/keys/upload") }) ?? []).contains { $0.status == 200 }
            })
            let knownAfterRetry = try await bob.track(alice.userID)
            let room = try await bob.createRoom(named: "After the refusal", encryption: .encrypted, members: [alice])
            let sent = try await bob.sendText("Can you read this?", to: room)
            try await app.open(room)
            try await app.settle("Bob's message readable on the Mac") { (try? app.shownMessages().contains { $0.event == sent }) == true }

            // Assert
            #expect(!knownAfterRefusal.contains(mac))
            #expect(knownAfterRetry.contains(mac))
            #expect(try app.shownMessages().first { $0.event == sent }?.text == "Can you read this?")
        }
    }
}

extension CapabilityApp {
    /// Advances the app's clock to its next deadline, one at a time and at most `limit` in all, until `done` holds.
    func advanceToDeadlines(_ what: String, limit: Duration, until done: () async -> Bool) async throws {
        var passed = Duration.zero
        while true {
            try await server.timeline.settle()
            if await done() {
                return
            }
            guard let next = time.nextDeadline, passed < limit else {
                throw CapabilityFailure.rested(what, report: "\(passed) passed: \(time.report)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            try await server.timeline.advance(by: step)
            passed += step
        }
    }
}
