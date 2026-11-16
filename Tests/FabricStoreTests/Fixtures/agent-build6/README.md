# A data root written by build 6

Written on 2026-11-16 by build 6's own code (commit `795dd0509`), so a later build's upgrade path can be tested against
what that build really stored. Nothing here was edited by hand; the three databases are as build 6 left them, with each
write-ahead log checkpointed into its file.

| File | What build 6 wrote |
|------|--------------------|
| `registry.sqlite` | `agent_access` at version 2: Claude Code (`GrantWorld.claude`) approved for alice at Read and Send, its grant body sealed in the options' first form (`new_people` and `joining`, both `dontAsk`, build 6's defaults) |
| `anchor.bin` | the grant anchor item's bytes (`MemoryGrantAnchor`), which a test hands to `MemoryGrantAnchor(value:)` |
| `accounts/1111…/store.sqlite` | alice's account store at build 6's module versions, initialised, holding one imported program command: a `respond_to_invite` accept (`sync.membership` join answering an invitation) with its pending intent, never attempted, and its `agent_command` row |
| `accounts/1111…/inbox.sqlite` | alice's inbox holding one program command build 6's background part submitted and nobody imported: a `join_conversation` join of a room not invited to |
| `commands.txt` | the two command IDs, `imported` and `queued` |

Alice is `GrantWorld.alice` (`1111…`). Every sealed value (grant bodies, the account store, the inbox) is under
`TestSealing`'s key for alice, derived from the account key with salt 0, which this build's `TestSealing` still derives.
`Build6Root` in `Tests/FabricRuntimeTests/AgentAccess/Grants/OldApprovalsRewrittenTests.swift` copies the root into a
scratch folder and opens each part.

## How it was made

A scratch checkout of `795dd0509` (`git worktree add --detach`, its `.tools` linked for the vendored binaries), with
build 6's `GrantWorld` given `make(at:anchor:)`, `MemoryGrantAnchor(value:)` and `rawValue()`, and the test below in
`Tests/FabricRuntimeTests/AgentAccess/Grants/`, run with
`swift test --scratch-path .build/b --filter Build6FixtureGenerator` through the limiter. Build 6's background part may
own only an initialised store, so the store is first marked initialised as build 6's app does. The join's handler is a
stand-in that creates the join's intent as build 6's membership handler does for a join with no history to share;
everything else is build 6's production code (the grant writer, the inbox, its submitter, the importer). The same
checkout's grant reader, given the registry this build's first launch rewrote, serves none of the program's grants and
lists its grant as damaged; on this file it serves the one grant.

```swift
import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Foundation
import Testing

/// Writes, with this build's (build 6's) own code, a data root holding a program approved for alice at Read and Send
/// in the options' first form, one of its commands imported and waiting to send, and one still in alice's inbox.
@Suite(.scratchDirectory)
struct Build6FixtureGenerator {
    static let out = URL(filePath: ".build/build6-fixture")

    @Test func generate() async throws {
        try? FileManager.default.removeItem(at: Self.out)
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        let paths = FabricPaths(root: Self.out)
        let world = try await GrantWorld.make(at: paths)
        try await world.approve(on: [GrantWorld.alice])
        guard let anchor = await world.anchor.rawValue() else { throw CancellationError() }
        try Data(anchor).write(to: Self.out.appending(path: "anchor.bin"))

        let store = StoreLocation(root: paths, account: GrantWorld.alice)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = world.sealing.sealing(for: GrantWorld.alice)
        let appLease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let app = try FencedWriter(store: store, lease: appLease, registry: .empty, sealing: world.sealing.sealing(for: GrantWorld.alice), feed: ChangeFeed())
        _ = try await app.write(.commandImport(TraceID.random()), context: CryptoStore.context) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        await app.release()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .agent, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        let inbox = try await InboxWriter.open(store.paths, profile: ConnectionProfile(.agent), sealing: keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: GrantWorld.alice, role: .agent, signals: RecordedSignals(), localImports: ImportTrigger())

        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("BUILDSIX"), account: GrantWorld.alice)
        var kinds = IntentKindRegistry()
        try kinds.register(MembershipKind(device: own, sender: UnreachableServer(), kinds: IntentKindRegistry(), route: .member, versions: NoFixtureVersions()))
        var handlers = CommandHandlerRegistry()
        try handlers.register(FixtureJoinHandler(creator: IntentCreator(kinds: kinds)))

        let invited = try RoomId("!invited:fabric.test")
        let accept = try Command(
            MembershipCommand(room: invited, action: .join(via: []), answersInvitation: true), lane: .serial(.room(invited)),
            origin: .agentAccess(AgentAccessOrigin(
                client: GrantWorld.claude.key, tool: try CommandTag("respond_to_invite"), arguments: try ArgumentDigest(bytes: Array(repeating: 3, count: 32)))))
        _ = try await submitter.submit(accept)
        let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: ManualTimeSource().timeSource)
        _ = try await importer.importPending()

        let lobby = try RoomId("!lobby:fabric.test")
        let join = try Command(
            MembershipCommand(room: lobby, action: .join(via: [])), lane: .serial(.room(lobby)),
            origin: .agentAccess(AgentAccessOrigin(
                client: GrantWorld.claude.key, tool: try CommandTag("join_conversation"), arguments: try ArgumentDigest(bytes: Array(repeating: 4, count: 32)))))
        _ = try await submitter.submit(join)

        let ids = "imported \(accept.id.description)\nqueued \(join.id.description)\n"
        try Data(ids.utf8).write(to: Self.out.appending(path: "commands.txt"))
    }
}

/// Creates the join's intent, as build 6's membership handler does for a join.
struct FixtureJoinHandler: CommandHandler {
    typealias Payload = MembershipCommand
    let creator: IntentCreator

    func handle(_ command: ImportedCommand<MembershipCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<MembershipKind>(command: command.context, payload: command.payload, dependencies: []), in: &txn)
    }
}

/// No versions known.
struct NoFixtureVersions: SupportedVersionsReading {
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        .unknown(.notYetLoaded)
    }
}

```
