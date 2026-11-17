import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The first message of a new direct chat when the app does not yet have the invited person's device list (EI 1.17,
/// C31), on a `ProcessRig` against tuwunel, under the app's default sharing policy (`crossSignedOnly`): carol is
/// matrix-nio and did everything right, her device signed by her own cross-signing identity before the chat exists.
/// The app's `POST /keys/query` after the chat's creation is held at its listener on the virtual clock (`answer`), so
/// the first message is sent while carol's list is being fetched; carol joins after the send and must read it, with no
/// second message.
@Suite(.scratchDirectory)
struct FirstMessageDeviceListSystemTests {
    /// Carol reads the first message whatever becomes of the app's device query: answered within the send's 10 s wait
    /// for device lists, answered only after it, or failed once and asked again.
    @Test(arguments: DeviceQueryAnswer.allCases)
    func crossSignedInviteeReadsTheFirstMessageSentBeforeHerDeviceListArrived(answer: DeviceQueryAnswer) async throws {
        try await ProcessRig.with { rig in
            try await DirectPeer.with(in: rig, prefix: "carol", extensions: [DirectPeer.trustExtensions]) { carol in
                // Arrange
                let app = try await rig.launch(.app)
                let account = try await rig.signIn("alice", through: app, sharingPolicy: "default")
                _ = try await app.waitForOwning(account.key)
                try await rig.deviceKeysPublished(of: account)
                try await DirectPeer.crossSign(carol)
                try await rig.settle()
                let mark = try await app.listener.log().count
                try await answer.arm(at: app.listener)
                let room = try await rig.openDirectChat(with: carol, account: account, through: app)

                // Act
                try await app.submitText("first words", to: room, account: account.key)
                try await rig.settle()
                try await rig.advance(by: answer.pause)
                try await rig.settle()
                try await carol.join(room)
                try await carol.syncOnce()
                let received = carol.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "first words" }
                let queries = try await app.listener.log(since: mark).filter { $0.path == DeviceQueryAnswer.path }
                let sends = try await app.listener.log(since: mark).filter { $0.path.contains("/send/m.room.encrypted/") }

                // Assert
                #expect(queries.first?.faults == [answer.fault])
                #expect(sends.count == 1)
                #expect(received.map { try? $0.data.decode(Bool.self, at: "decrypted") } == [true])
                #expect(carol.peer.events(named: "undecryptable").isEmpty)
            }
        }
    }

    /// The key owed to carol survives a change of owner: the `sender` sends the first message while carol's list is
    /// past the send's wait, gets out of the way (the app quits and the background part takes over, or the app opens
    /// beside the background part that sent), and the next owner, which learns carol's device from its own query, sends
    /// her the key; carol reads the message, sent once.
    @Test(arguments: [HostRoleArgument.app, .agent])
    func theNextOwnerSendsTheKeyOwedToAnInviteeWhoseListArrivesAfterTheHandover(sender: HostRoleArgument) async throws {
        try await ProcessRig.with { rig in
            try await DirectPeer.with(in: rig, prefix: "carol", extensions: [DirectPeer.trustExtensions]) { carol in
                // Arrange
                let owner = try await rig.launch(sender)
                let account = try await rig.signIn("alice", through: owner, sharingPolicy: "default")
                let first = try await owner.waitForOwning(account.key)
                try await rig.deviceKeysPublished(of: account)
                try await DirectPeer.crossSign(carol)
                try await rig.settle()
                try await DeviceQueryAnswer.afterTheWait.arm(at: owner.listener)
                let room = try await rig.openDirectChat(with: carol, account: account, through: owner)
                try await owner.submitText("first words", to: room, account: account.key)
                try await rig.settle()
                try await rig.advance(by: .seconds(10))
                try await rig.settle()
                let sentBefore = try await owner.listener.log().filter { $0.path.contains("/send/m.room.encrypted/") }.count

                // Act
                let next = try await rig.nextOwner(after: owner, generation: first, account: account)
                try await rig.settle()
                try await carol.join(room)
                try await carol.syncOnce()
                let received = carol.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "first words" }
                let sentAfter = try await next.listener.log().filter { $0.path.contains("/send/m.room.encrypted/") }.count

                // Assert
                #expect(sentBefore == 1)
                #expect(sentAfter == 0)
                #expect(received.map { try? $0.data.decode(Bool.self, at: "decrypted") } == [true])
                #expect(carol.peer.events(named: "undecryptable").isEmpty)
            }
        }
    }
}

/// What the app's first `POST /keys/query` after the chat's creation meets at its listener.
enum DeviceQueryAnswer: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Answered after 5 s, within the send's 10 s wait for device lists.
    case withinTheWait
    /// Answered after 20 s, past the send's wait.
    case afterTheWait
    /// Answered 500 without reaching the server; the app asks again after its back-off.
    case failsOnce

    /// The path of a device query.
    static let path = "/_matrix/client/v3/keys/query"

    var testDescription: String {
        rawValue
    }

    /// How far the rig's clocks move after the send: past the hold, or through the back-off of the query's retry.
    var pause: Duration {
        switch self {
        case .withinTheWait: .seconds(5)
        case .afterTheWait: .seconds(20)
        case .failsOnce: .seconds(30)
        }
    }

    /// The fault the listener logs for the held query.
    var fault: String {
        switch self {
        case .withinTheWait, .afterTheWait: "delay"
        case .failsOnce: "replace"
        }
    }

    /// Arms the hold at `listener`.
    func arm(at listener: FaultProxy) async throws {
        let match = ProxyMatch.exactPath(Self.path, method: .post)
        switch self {
        case .withinTheWait: try await listener.addRule(match, .delay(.seconds(5), at: .request), times: 1)
        case .afterTheWait: try await listener.addRule(match, .delay(.seconds(20), at: .request), times: 1)
        case .failsOnce:
            let failure = ReplacementResponse(status: 500, body: .text("500 Internal Server Error"), contentType: "text/plain")
            try await listener.addRule(match, .replace(failure, forward: .never), times: 1)
        }
    }
}
