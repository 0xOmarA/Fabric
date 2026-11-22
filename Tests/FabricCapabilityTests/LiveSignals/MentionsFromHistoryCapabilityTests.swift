import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Mentions in encrypted history from before this Mac signed in, through the app as it ships, on tuwunel and on Synapse
/// (DESIGN.md 3.5.6 "Older mentions"; the owner's first day: "the Mentions tab did nothing"). A server cannot see inside an
/// encrypted message, so its notifications list never reports a mention in one; only this Mac, once it can read the
/// message, finds it, by the rule a mention arriving now is decided by.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsFromHistoryCapabilityTests {
    /// Bob mentions Alice in the encrypted Secret plans twice while only her first Mac exists, which backs the room's key up:
    /// an old mention, 25 plain messages, then a recent one. Her new Mac signs in, opens the Mentions tab, and enters the
    /// recovery key: the recent mention, which its first sync stored undecryptable, appears in the tab without the
    /// conversation being opened (Bob's newer Lobby is the one the first Home visit opens), and the end line says older
    /// encrypted messages are still to be read; nothing notifies and
    /// nothing is sent. Its row opens the conversation at the message; scrolling back there loads the old mention, which
    /// takes its place below, and once the conversation is read back to its start the end line says there is nothing older.
    @Test(arguments: HomeserverKind.allCases) func encryptedMentionsFromBeforeThisMacAppearOnceReadable(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Secret plans", encryption: .encrypted, members: [alice])
            let first = try await scenario.launchApp()
            _ = try await first.signIn(alice)
            try await first.settle(identity: "the first Mac verified by its own identity") { $0 == .verified }
            let made = try await first.perform(.setUpRecovery(.randomKey))
            guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                Issue.record("setting up recovery ended \(made)")
                return
            }
            let enabled = try await first.perform(.enableBackup)
            let server = scenario.server
            try await first.settle("the first Mac's keys at the server", untilAsync: {
                (try? await server.devicesWithKeys(of: alice.userID, as: bob.account))?.isEmpty == false
            })
            try await bob.sync()
            let old = try await Self.sendMention(of: alice.userID, saying: "the old plan, can you check it?", as: bob, to: room)
            for number in 1...25 {
                _ = try await bob.sendText("plain message \(number)", to: room)
            }
            let recent = try await Self.sendMention(of: alice.userID, saying: "and the new one?", as: bob, to: room)
            let lobby = try await bob.createRoom(named: "Lobby", encryption: .plain, members: [alice])
            _ = try await bob.sendText("Welcome", to: lobby)
            let backup = try #require(try await scenario.server.backupVersion(as: alice))
            try await first.settle("Bob's room key backed up", untilAsync: {
                let sessions = try? await scenario.server.backedUpSessions(in: room, version: backup.version, as: alice)
                return sessions?.isEmpty == false && (try? first.securityOverview()?.backup.activity) == .upToDate
            })
            try await first.quit()
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let window = try app.window
            try await app.settle(identity: "the new Mac unverified, with recovery set up") {
                if case .thisDeviceUnverified(let options) = $0 { options.recovery == .configured } else { false }
            }
            try await app.settle("Secret plans listed") { session.listModel.content.items.contains { $0.id == room } }
            let reachedTab = try await MentionsViewCapabilityTests.click(try #require(window.shell.rail.mentionsTile), in: app)
            let list = try #require(window.mentionsList)
            try await MentionsViewCapabilityTests.scrollToEnd(list, in: app)
            try await app.settle("the server's list asked and empty") { list.older == OlderMentions.none }
            let beforeKeys = list.displayed.map(\.id)
            let mark = try await app.listener.logMark()

            // Act
            let entered = try await app.perform(.enterRecovery(.recoveryKey(shown)))
            try await app.settle(identity: "the new Mac verified") { $0 == .verified }
            try await app.settle("the recent mention listed from the restored key") { list.displayed.contains { $0.id == recent } }
            let afterKeys = list.displayed.map(\.id)
            let lineAfterKeys = list.endLine
            let openedBefore = window.session?.shownRoom
            let deliveredAfterKeys = try app.deliveredNotifications()
            let sentAfterKeys = try await Self.othersSee(app, since: mark)
            let recentRow = try #require(list.displayed.firstIndex { $0.id == recent })
            let reachedRecent = try await MentionsViewCapabilityTests.click(row: recentRow, of: list, in: app)
            try await app.settle("Secret plans open at the recent mention") {
                window.session?.shownRoom == room && (try? app.shownItem(recent)) != nil
            }
            try await Self.scrollBack(in: app, until: "the old mention listed") { list.displayed.contains { $0.id == old } }
            let afterScroll = list.displayed.map(\.id)
            try await Self.scrollBack(in: app, until: "the conversation read back to its start") { list.endLine == "No older mentions." }
            let oldRow = try #require(list.displayed.firstIndex { $0.id == old })
            let reachedOld = try await MentionsViewCapabilityTests.click(row: oldRow, of: list, in: app)
            try await app.settle("Secret plans open at the old mention") { (try? app.shownItem(old)) != nil }
            let delivered = try app.deliveredNotifications()

            // Assert
            #expect(enabled.succeeded)
            #expect(reachedTab)
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(!beforeKeys.contains(recent) && !beforeKeys.contains(old))
            #expect(afterKeys.first == recent)
            #expect(lineAfterKeys == "Older encrypted messages are checked for mentions once this Mac can read them.")
            #expect(openedBefore != room, "the conversation was open before its mention was listed")
            #expect(deliveredAfterKeys.isEmpty, "notified: \(deliveredAfterKeys)")
            #expect(sentAfterKeys.isEmpty, "sent while listing: \(sentAfterKeys)")
            #expect(reachedRecent && reachedOld)
            #expect(afterScroll == [recent, old])
            #expect(delivered.isEmpty, "notified: \(delivered)")
        }
    }

    /// Bob's `m.room.message` that mentions `user` by `m.mentions` (spec "User and room mentions"), encrypted as the room is;
    /// its event.
    static func sendMention(of user: UserId, saying body: String, as bob: SecurityPeer, to room: RoomId) async throws -> EventId {
        let content: JSONValue = ["msgtype": "m.text", "body": .string(body), "m.mentions": ["user_ids": [.string(user.rawValue)]]]
        let sent = try await bob.nio.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.room.message", "content": content])
        return try sent.decode(EventId.self, at: "event_id")
    }

    /// The requests since `mark` another person could see: receipts, read markers, typing notices.
    static func othersSee(_ app: CapabilityApp, since mark: Int) async throws -> [String] {
        try await app.listener.log(since: mark)
            .filter { entry in ["PUT", "POST"].contains(entry.method) && ["/receipt/", "/read_markers", "/typing/"].contains { entry.path.contains($0) } }
            .map(\.path)
    }

    /// Scrolls the open conversation to its top as the person does, again after each page comes in, until `done`, at most
    /// 20 times.
    static func scrollBack(in app: CapabilityApp, until what: String, _ done: () -> Bool) async throws {
        let timeline = try app.window.timeline
        for _ in 0..<20 where !done() {
            timeline.view.layoutSubtreeIfNeeded()
            timeline.scrollView.contentView.scroll(to: .zero)
            timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
            try await app.settle("a page of older messages asked for") { true }
        }
        try await app.settle(what, until: done)
    }
}
