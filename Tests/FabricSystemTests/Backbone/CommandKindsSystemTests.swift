import FabricCore
import FabricJSON
import FabricNotify
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Commands and intents a build does not know (backbone 3.8, 4.2, 4.3; DC 5.6; attack R3-INTEGRITY-10): the row waits,
/// in its lane, until a build that knows it runs it, and only its own lane waits.
@Suite(.serialized, .scratchDirectory)
struct CommandKindsSystemTests {
    /// BB-A30 with two builds on one root: hosts of this build are the older build and a host started with
    /// `--registrations next` is the newer one, which knows the command kind `fabric.next.sendRoomEvent` and writes
    /// `sync.sendRoomEvent` intents one payload version past this build's current one (CR-W10-3-1; both run one
    /// executable, so the inbox's `min_writer_build` stamp is the same for both: a weaker oracle for backbone 3.8's
    /// acceptance of an older writer).
    ///
    /// The older agent owns and meets a row of the newer kind in room R, a known send behind it in R and a send in S:
    /// the S send goes out while both R rows stay in the inbox in order, without tombstones. The newer app takes over
    /// and sends both R messages in order. While it owns, the older agent receives a reply to a notification of the newer
    /// app's, which the inbox accepts and the newer owner sends once. Intent variant: while the proxy holds every send
    /// unanswered, the newer owner imports a send into an intent of the newer payload version and quits with its request
    /// in flight; the older agent, owning again,
    /// neither runs nor writes that intent (its attempts, step and sealed payload stay as the newer build left them) and
    /// its later send in R waits behind it while a send in S goes out; a newer owner then sends both, in order, once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func unknownCommandKindWaitsInInboxAndRunsAfterUpdate() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let older = try await scenario.launch(.agent)
            let account = try await scenario.signIn("update", through: older)
            try await older.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let roomR = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let roomS = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let inbox = scenario.root.appending(path: "accounts/\(account.key.rawValue)/inbox.sqlite", directoryHint: .notDirectory)
            let newerArguments = ["--registrations", "next"]
            let newerSendVersion = SendRoomEventKind.payloadVersions.current + 1

            // Act
            let unknown = try await older.submitSend("newer kind in R", to: roomR, account: account.key, commandKind: "fabric.next.sendRoomEvent")
            let behind = try await older.submitSend("known send behind it in R", to: roomR, account: account.key)
            try await older.submitText("send in S", to: roomS, account: account.key)
            try await scenario.waitForSent(["send in S"], in: roomS, by: account, viewer: bob.account)
            let rWhileOlder = try await scenario.sentBodies(in: roomR, by: account, viewer: bob.account)
            let inboxWhileOlder = try DatabaseWriteLock.values(of: "SELECT lower(hex(command_id)) FROM command ORDER BY seq", in: inbox)
            let tombstonesWhileOlder = try await older.importedCommands(of: account.key)
            let newer = try await scenario.launch(.app, arguments: newerArguments)
            let newerGeneration = try await newer.waitForOwning(account.key)
            try await scenario.waitForSent(["newer kind in R", "known send behind it in R"], in: roomR, by: account, viewer: bob.account)
            _ = try await bob.sendText("asking for a reply", to: roomS)
            let notification = try await scenario.notification(mentioning: "asking for a reply")
            let reply = try await older.command(
                "respond",
                [
                    "identifier": .string(notification.identifier.rawValue), "category": .string(notification.category.rawValue), "action": "reply",
                    "text": "reply through the older agent", "activation": .string(notification.activation.text),
                ])
            try await scenario.waitForSent(["send in S", "reply through the older agent"], in: roomS, by: account, viewer: bob.account)
            try await older.controller.stop()
            let unanswered = try await scenario.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .blackHole)
            let ahead = try await newer.submitSend("newer payload version in R", to: roomR, account: account.key)
            try await eventually("the newer owner's send is in flight", timeout: .seconds(30), interval: .milliseconds(100)) {
                try await scenario.proxy.pending().blackHoles >= 1
            }
            try await newer.quit()
            try await scenario.proxy.removeRule(unanswered)
            let leftByNewer = try scenario.storedIntents(of: account).first { $0.id == ahead.command }
            try await older.controller.resume()
            try await older.waitForOwning(account.key, after: newerGeneration)
            let waiting = try await older.submitSend("older send behind the newer intent", to: roomR, account: account.key)
            try await older.submitText("send in S while R waits", to: roomS, account: account.key)
            try await scenario.waitForSent(["send in S", "reply through the older agent", "send in S while R waits"], in: roomS, by: account, viewer: bob.account)
            let intentsLeftByOlder = try scenario.storedIntents(of: account)
            let rWhileOlderAgain = try await scenario.sentBodies(in: roomR, by: account, viewer: bob.account)
            let updated = try await scenario.launch(.app, arguments: newerArguments)
            try await updated.waitForOwning(account.key)
            try await scenario.waitForSent(
                ["newer kind in R", "known send behind it in R", "newer payload version in R", "older send behind the newer intent"], in: roomR,
                by: account, viewer: bob.account)
            let rFinal = try await scenario.sentBodies(in: roomR, by: account, viewer: bob.account)
            let sFinal = try await scenario.sentBodies(in: roomS, by: account, viewer: bob.account)

            // Assert
            #expect(try reply.decode(String.self, at: "outcome").hasPrefix("submitted"))
            #expect(rWhileOlder.isEmpty)
            #expect(inboxWhileOlder == [unknown.command, behind.command])
            #expect(!tombstonesWhileOlder.contains(unknown.command))
            #expect(!tombstonesWhileOlder.contains(behind.command))
            #expect(leftByNewer?.kind == "sync.sendRoomEvent")
            #expect(leftByNewer?.payloadVersion == newerSendVersion)
            #expect(intentsLeftByOlder.first { $0.id == ahead.command } == leftByNewer)
            #expect(intentsLeftByOlder.contains { $0.id == waiting.command })
            #expect(rWhileOlderAgain == ["newer kind in R", "known send behind it in R"])
            #expect(rFinal == ["newer kind in R", "known send behind it in R", "newer payload version in R", "older send behind the newer intent"])
            #expect(sFinal == ["send in S", "reply through the older agent", "send in S while R waits"])
        }
    }
}

/// One row of an account store's `intent` table as the system's `sqlite3` reads it (its unsealed columns and the sealed
/// payload's bytes).
struct StoredIntent: Sendable, Equatable {
    /// The intent's ID, 32 hex digits (a command-born intent's is its command's).
    let id: String
    /// The kind.
    let kind: String
    /// The attempts so far.
    let attempts: Int64
    /// The step's raw value.
    let step: String
    /// The payload version it was written at.
    let payloadVersion: Int64
    /// The sealed payload as stored, in hex: any rewrite of the row seals it anew.
    let sealedPayload: String
}

extension SystemHost {
    /// The command IDs of `account`'s import tombstones.
    func importedCommands(of account: AccountKey) async throws -> [String] {
        try await probe("imported", account: account).decode([String].self, at: "commands")
    }
}

extension SystemScenario {
    /// The bodies of the `m.room.message` events `account`'s user sent to `room`, oldest first, as the server shows them
    /// to `viewer`.
    func sentBodies(in room: RoomId, by account: SystemAccount, viewer: TestAccount) async throws -> [String] {
        try await serverMessages(in: room, as: viewer).compactMap { event in
            guard (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue,
                (try? event.decode(String.self, at: "type")) == "m.room.message"
            else {
                return nil
            }
            return try? event.member("content").decode(String.self, at: "body")
        }
    }

    /// Waits until the server shows exactly `bodies`, in order, as what `account`'s user sent to `room`.
    func waitForSent(_ bodies: [String], in room: RoomId, by account: SystemAccount, viewer: TestAccount) async throws {
        try await eventually("\(bodies.count) messages reach the server", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await sentBodies(in: room, by: account, viewer: viewer) == bodies
        }
    }

    /// The first notification of the shared center whose body contains `text`.
    func notification(mentioning text: String) async throws -> PresenterRequest {
        try await eventuallyFinds("a notification mentioning \(text)", timeout: .seconds(60), interval: .milliseconds(100)) {
            try NotificationJournal(file: center).adds().first { $0.content.body.contains(text) }
        }
    }

    /// The intent rows of `account`'s store, oldest first, read by the system's `sqlite3` (no host lock is taken, so a
    /// frozen host standing by changes nothing).
    func storedIntents(of account: SystemAccount) throws -> [StoredIntent] {
        let store = root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory)
        let query = "SELECT lower(hex(intent_id)) || '|' || kind || '|' || attempts || '|' || step || '|' || payload_version || '|' || lower(hex(payload)) FROM intent ORDER BY created_commit"
        return try DatabaseWriteLock.values(of: query, in: store).map { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let attempts = Int64(fields[2]), let version = Int64(fields[4]) else {
                throw HarnessFailure.malformed(what: "an intent row", reason: line)
            }
            return StoredIntent(id: fields[0], kind: fields[1], attempts: attempts, step: fields[3], payloadVersion: version, sealedPayload: fields[5])
        }
    }
}
