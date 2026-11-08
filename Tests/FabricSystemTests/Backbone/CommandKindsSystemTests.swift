import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Foundation
import Testing

/// Commands and intents a build does not know (backbone 3.8, 4.2, 4.3; DC 5.6; attack R3-INTEGRITY-10) on the in-process
/// `HostRig`: the row waits, in its lane, until a build that knows it runs it, and only its own lane waits. Every read
/// of the server, the store or the center follows a settle of the rig.
@Suite(.scratchDirectory)
struct CommandKindsSystemTests {
    /// BB-A30 with two builds on one root: members of this build are the older build and a member launched with
    /// `--registrations next` is the newer one, which knows the command kind `fabric.next.sendRoomEvent` and writes
    /// `sync.sendRoomEvent` intents one payload version past this build's current one (CR-W10-3-1; both run one
    /// composition, so the inbox's `min_writer_build` stamp is the same for both: a weaker oracle for backbone 3.8's
    /// acceptance of an older writer).
    ///
    /// The older agent owns and meets a row of the newer kind in room R, a known send behind it in R and a send in S:
    /// the S send goes out while both R rows stay in the inbox in order, without tombstones. The newer app takes over
    /// and sends both R messages in order. While it owns, the older agent receives a reply to a notification of the newer
    /// app's, which the inbox accepts and the newer owner sends once. Intent variant: the older agent is stopped
    /// (`SIGSTOP`) and the server holds every room `PUT`; the newer owner imports a send into an intent of the newer
    /// payload version and quits with its request held, which withdraws it; the older agent, continued and owning
    /// again, neither runs nor writes that intent (its attempts, step and sealed payload stay as the newer build left
    /// them) and its later send in R waits behind it while a send in S goes out; a newer owner then sends both, in
    /// order, once.
    @Test func unknownCommandKindWaitsInInboxAndRunsAfterUpdate() async throws {
        try await HostRig.with(named: "command-kinds") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let older = catchUp.owner
            let account = catchUp.account
            let rooms = try await catchUp.pairRooms(2)
            let roomR = rooms[0]
            let roomS = rooms[1]
            let kinds = KindRig(rig: rig, account: account)
            let newerArguments = ["--registrations", "next"]
            let newerSendVersion = SendRoomEventKind.payloadVersions.current + 1
            let roomPuts = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/")

            // Act
            let unknown = try await older.submitSend("newer kind in R", to: roomR, account: account.key, commandKind: "fabric.next.sendRoomEvent")
            let behind = try await older.submitSend("known send behind it in R", to: roomR, account: account.key)
            try await older.submitText("send in S", to: roomS, account: account.key)
            try await rig.time.settle()
            let sWhileOlder = kinds.sentBodies(in: roomS)
            let rWhileOlder = kinds.sentBodies(in: roomR)
            let inboxWhileOlder = try kinds.inboxCommands()
            let tombstonesWhileOlder = try await kinds.importedCommands(through: older)
            let newer = try await rig.launch(.app, newerArguments)
            let newerGeneration = try await newer.waitForOwning(account.key)
            try await rig.time.settle()
            let rUnderNewer = kinds.sentBodies(in: roomR)
            _ = try await catchUp.bob.send(text: "asking for a reply", in: roomS)
            try await catchUp.settlePresented()
            let notification = try #require(try catchUp.center().adds.first { $0.request.content.body.contains("asking for a reply") }).request
            let reply = try await older.command(
                "respond",
                [
                    "identifier": .string(notification.identifier.rawValue), "category": .string(notification.category.rawValue), "action": "reply",
                    "text": "reply through the older agent", "activation": .string(notification.activation.text),
                ])
            try await rig.time.settle()
            let sAfterReply = kinds.sentBodies(in: roomS)
            try older.pause()
            rig.server.hold(roomPuts)
            let ahead = try await newer.submitSend("newer payload version in R", to: roomR, account: account.key)
            _ = await rig.server.awaitRequest(roomPuts)
            try await rig.time.settle()
            try await newer.quit()
            rig.server.release(roomPuts)
            let leftByNewer = try kinds.storedIntents().first { $0.id == ahead.command }
            try await older.resume()
            _ = try await older.waitForOwning(account.key, after: newerGeneration)
            let waiting = try await older.submitSend("older send behind the newer intent", to: roomR, account: account.key)
            try await older.submitText("send in S while R waits", to: roomS, account: account.key)
            try await rig.time.settle()
            let intentsLeftByOlder = try kinds.storedIntents()
            let rWhileOlderAgain = kinds.sentBodies(in: roomR)
            let sWhileOlderAgain = kinds.sentBodies(in: roomS)
            let updated = try await rig.launch(.app, newerArguments)
            _ = try await updated.waitForOwning(account.key)
            try await rig.time.settle()
            let rFinal = kinds.sentBodies(in: roomR)
            let sFinal = kinds.sentBodies(in: roomS)

            // Assert
            #expect(sWhileOlder == ["send in S"])
            #expect(rWhileOlder.isEmpty)
            #expect(inboxWhileOlder == [unknown.command, behind.command])
            #expect(!tombstonesWhileOlder.contains(unknown.command))
            #expect(!tombstonesWhileOlder.contains(behind.command))
            #expect(rUnderNewer == ["newer kind in R", "known send behind it in R"])
            #expect(try reply.decode(String.self, at: "outcome").hasPrefix("submitted"))
            #expect(sAfterReply == ["send in S", "reply through the older agent"])
            #expect(leftByNewer?.kind == "sync.sendRoomEvent")
            #expect(leftByNewer?.payloadVersion == newerSendVersion)
            #expect(intentsLeftByOlder.first { $0.id == ahead.command } == leftByNewer)
            #expect(intentsLeftByOlder.contains { $0.id == waiting.command })
            #expect(rWhileOlderAgain == ["newer kind in R", "known send behind it in R"])
            #expect(sWhileOlderAgain == ["send in S", "reply through the older agent", "send in S while R waits"])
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

/// The readings of the command-kind scenario on a `HostRig`: what the server holds of the account's sends, and the
/// account's inbox, intents and import tombstones.
struct KindRig: Sendable {
    /// The rig.
    let rig: HostRig
    /// The account.
    let account: RigAccount

    /// The bodies of the `m.room.message` events the account's user sent to `room`, oldest first, as the server holds
    /// them.
    func sentBodies(in room: RoomId) -> [String] {
        rig.model.timeline(of: room).compactMap { event in
            guard event.sender == account.user.userId.rawValue, event.type == "m.room.message" else {
                return nil
            }
            return event.content.field("body")?.textValue
        }
    }

    /// The command IDs of the account's inbox, in sequence order, read by the system's `sqlite3`.
    func inboxCommands() throws -> [String] {
        try DatabaseWriteLock.values(of: "SELECT lower(hex(command_id)) FROM command ORDER BY seq", in: file("inbox.sqlite"))
    }

    /// The command IDs of the account's import tombstones, as `host` reads them.
    func importedCommands(through host: some HostEndpoint) async throws -> [String] {
        try await host.probe("imported", account: account.key).decode([String].self, at: "commands")
    }

    /// The intent rows of the account's store, oldest first, read by the system's `sqlite3` (no member's lock is taken,
    /// so a stopped member standing by changes nothing).
    func storedIntents() throws -> [StoredIntent] {
        let query = "SELECT lower(hex(intent_id)) || '|' || kind || '|' || attempts || '|' || step || '|' || payload_version || '|' || lower(hex(payload)) FROM intent ORDER BY created_commit"
        return try DatabaseWriteLock.values(of: query, in: file("store.sqlite")).map { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let attempts = Int64(fields[2]), let version = Int64(fields[4]) else {
                throw HarnessFailure.malformed(what: "an intent row", reason: line)
            }
            return StoredIntent(id: fields[0], kind: fields[1], attempts: attempts, step: fields[3], payloadVersion: version, sealedPayload: fields[5])
        }
    }

    /// The account directory's file `name`.
    private func file(_ name: String) -> URL {
        rig.root.appending(path: "accounts/\(account.key.rawValue)/\(name)", directoryHint: .notDirectory)
    }
}
