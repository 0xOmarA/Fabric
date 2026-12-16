import AppKit
import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPlatform
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The app role of the real bundle in the `gui` suite (ES 4.3; PN-S40, C100): `Fabric.app` assembled by `scripts/bundle.sh
/// --suite gui` (or `--suite bench` for the `app.*` scenarios) and launched through LaunchServices on a scratch data
/// root and a test-run Keychain namespace, with the registrar off (`--no-agent-registration`) and its launch milestones
/// in a suite report (`FABRIC_APP_REPORT`), all honoured only by suite bundles (backbone 1.4.1).
///
/// A launch is the acceptance runner's (`axdrive launch`, scripts/acceptance/kit.py `Row.launch`): a new instance that
/// LaunchServices never activates and never adds to Recent Items, its windows on the built-in display, its frames from
/// the suite bundle's timer, a stand-in person who is not there (`FABRIC_SUITE_ATTENTION=idle`, so the copy never reads
/// the Mac's own input, lock or sleep), and its Library folders in a scratch home (`CFFIXED_USER_HOME`). Its secrets stay
/// in the root's keychain file (`RunKeychain`) and it quits through its own quit path (`quitAwaitingExit`), never an
/// Apple event.
enum AppBundleRig {
    /// Assembles the suite bundle `suite` into a folder of the running test's scratch scope.
    static func assemble(suite: String) throws -> GuiAgentBundle {
        guard suite != "gui" else {
            return try GuiAgentBundle.assemble()
        }
        let output = try TestScratch.newFolder(named: "\(suite)-bundle")
        let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh")
        let outcome = try ToolRun.run(
            script.path(percentEncoded: false),
            ["--suite", suite, "--output", output.path(percentEncoded: false), "--scratch-path", GuiSuite.buildFolder.path(percentEncoded: false)])
        guard outcome.status == 0 else {
            throw AgentRigError.tool("bundle.sh --suite \(suite) exited \(outcome.status): \(outcome.standardError)")
        }
        let app = output.appending(path: "Fabric.app", directoryHint: .isDirectory)
        return GuiAgentBundle(app: app, build: try GuiAgentBundle.build(of: app))
    }

    /// Launches a new instance of `bundle` through LaunchServices on `root`, opening `urls`, reporting to `report`, with
    /// the suite settings of `environment` added and the run's signpost switch passed on (LaunchServices gives the app
    /// none of this process's environment). Copies open in the background. Only the explicitly opted-in foreground
    /// launch check requests activation on its isolated desktop.
    @MainActor
    static func open(
        _ bundle: GuiAgentBundle, root: URL, keychainRun: String, report: URL, urls: [URL] = [], arguments: [String] = [],
        environment: [String: String] = [:], foreground: Bool = false
    ) async throws -> NSRunningApplication {
        if foreground {
            guard GuiSuite.isOptedIn, GuiSuite.mayTakeTheScreen,
                ProcessInfo.processInfo.environment["FABRIC_TEST_FOREGROUND_LAUNCH"] == "1" else {
                throw AgentRigError.tool("foreground launch requires an explicitly enabled GUI session")
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = foreground
        configuration.addsToRecentItems = false
        configuration.arguments = try launchArguments(arguments)
        configuration.environment = try launchEnvironment(root: root, keychainRun: keychainRun, report: report).merging(environment) { _, added in added }
        if urls.isEmpty {
            return try await NSWorkspace.shared.openApplication(at: bundle.app, configuration: configuration)
        }
        return try await NSWorkspace.shared.open(urls, withApplicationAt: bundle.app, configuration: configuration)
    }

    /// A copy's launch arguments in the order that leaves AppKit nothing to open as a file (`scripts/suite-launch-arguments`
    /// header): the shared `-Key value` settings, the quit sheet's silenced reasons, the caller's own arguments, and the
    /// flag that takes no value last. Throws when the list would still leave something over, naming it.
    static func launchArguments(_ arguments: [String]) throws -> [String] {
        let launch = try suiteLaunchArguments() + quitSheetSilenced + arguments + ["--no-agent-registration"]
        let strays = appKitStrays(launch)
        guard strays.isEmpty else {
            throw AgentRigError.tool("AppKit would open \(strays) as files from the launch arguments \(launch)")
        }
        return launch
    }

    /// What AppKit would open as files from launch `arguments`: it reads an argument that starts with "-" as a key and the
    /// next argument, whatever it is, as its value, and anything else as a file to open (row A9, 2026-11-17).
    static func appKitStrays(_ arguments: [String]) -> [String] {
        var strays: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index].hasPrefix("-") {
                index += 2
            } else {
                strays.append(arguments[index])
                index += 1
            }
        }
        return strays
    }

    /// The arguments every launch of a test copy passes (`scripts/suite-launch-arguments`, one per line, `#` lines left
    /// out): AutoFill off, as real launch arguments AppKit reads as the process's own defaults.
    static func suiteLaunchArguments() throws -> [String] {
        let file = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/suite-launch-arguments")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The quit sheet's reasons about the background agent and the notification permission (PN 1.10.4), silenced for a
    /// launched copy as "Don't ask again" silences them, through AppKit's argument defaults (`-FabricQuitSheetSilenced`,
    /// the key `DefaultsQuitSuppression` reads): a copy runs without its own agent registration
    /// (`--no-agent-registration`) and under an identifier that never asked for permission, so it would ask on every
    /// quit, and nothing here may answer a sheet. The sheet itself is the acceptance rows' to check.
    static let quitSheetSilenced = [
        "-FabricQuitSheetSilenced",
        "(loginItemNeedsApproval, agentNotRunning.registerFailed, agentNotRunning.noLiveAgent, agentOutdated, "
            + "notificationsNotAuthorized.notDetermined, notificationsNotAuthorized.denied)",
    ]

    /// The settings of a launched copy, as the acceptance runner gives its copies (`Row.launch_environment`): the data root,
    /// the keychain run, the report, the run's forwarded settings, then the built-in display, the timer's frames, the
    /// stand-in person who is not there and a scratch home for its Library folders, whatever the run forwarded.
    static func launchEnvironment(root: URL, keychainRun: String, report: URL) throws -> [String: String] {
        let home = try TestScratch.newFolder(named: "copy-home")
        return [
            "FABRIC_DATA_ROOT": root.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": keychainRun, "FABRIC_APP_REPORT": report.path(percentEncoded: false),
        ].merging(LaunchForwarding.variables()) { _, forwarded in forwarded }.merging([
            WindowScreenRequest.variable: WindowScreenRequest.builtin, "FABRIC_SUITE_FRAMES": "timer", "FABRIC_SUITE_ATTENTION": "idle",
            "CFFIXED_USER_HOME": home.path(percentEncoded: false),
        ]) { _, fixed in fixed }
    }

    /// Asks the copy running on `root` to quit and returns once `application` has terminated. The request is the one the
    /// agent passes on when a quit reaches it (`quitRequested`, posted on the root's signal namespace,
    /// `DistributedProcessSignals.namespace(root:)`), which the app answers as its Quit menu item (`NSApplication.terminate`),
    /// so the delegate and the quit sheet decide as for any quit. Never `NSRunningApplication.terminate()`: that sends the
    /// quit Apple event without the no-consent flag, so macOS may ask the person at the Mac for Automation consent. The
    /// copies of every other root, the channel's roles included, never see it. No deadline: an app that never quits leaves
    /// the wait to the runner's watchdog.
    @MainActor
    static func quitAwaitingExit(_ application: NSRunningApplication, root: URL) async {
        let namespace = DistributedProcessSignals.namespace(root: URL(filePath: root.path(percentEncoded: false), directoryHint: .isDirectory))
        await awaitExit(application, after: { DistributedProcessSignals(namespace: namespace).post(.quitRequested) })
    }

    /// The environment of a self-test started directly from the bundle's executable (`--self-test webrtc|media`): a
    /// scratch data root and a test-run keychain of its own, which every test copy needs or it refuses to start
    /// (`SuiteIsolation`), a scratch home for its Library folders, the report file and `added`.
    static func selfTestEnvironment(report: URL, adding added: [String: String] = [:]) throws -> [String: String] {
        [
            "FABRIC_DATA_ROOT": try TestScratch.newFolder(named: "selftest-root").path(percentEncoded: false),
            "FABRIC_KEYCHAIN_RUN": "selftest-\(UUID().uuidString.prefix(8).lowercased())", "FABRIC_APP_REPORT": report.path(percentEncoded: false),
            "CFFIXED_USER_HOME": try TestScratch.newFolder(named: "selftest-home").path(percentEncoded: false),
        ].merging(added) { _, added in added }
    }

    /// Removes the scratch bundle from the LaunchServices database, so LaunchServices never launches a stale copy.
    static func unregister(_ bundle: GuiAgentBundle) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try? ToolRun.run(lsregister, ["-u", bundle.app.path(percentEncoded: false)])
    }
}

/// The suite report of one launch (`FABRIC_APP_REPORT`): one JSON object per line, as `SuiteReportFile` writes it.
struct AppReport: Sendable {
    /// The file.
    let file: URL

    /// A report file of the running test's scratch scope.
    static func make(named name: String) throws -> AppReport {
        AppReport(file: try TestScratch.newFolder(named: "app-report").appending(path: "\(name).jsonl"))
    }

    /// The report's lines so far.
    func lines() -> [JSONView] {
        guard let data = try? Data(contentsOf: file) else {
            return []
        }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDocument.parse(Array($0)).root }
    }

    /// The `event` members of every line, in order.
    var events: [String] {
        lines().compactMap { try? $0.decode(String.self, at: "event") }
    }
}

/// A data root seeded directly through DC's production writers for the `app.*` scenarios: one account whose store is
/// bound to this Mac and to a sealing item placed in the login keychain under a test-run namespace, with `rooms` rooms
/// each holding one message. The writers take their time from one manual clock that nothing advances, so every commit
/// is stamped with the same instant and no step waits on time.
struct SeededAppRoot: Sendable {
    /// The data root.
    let root: URL
    /// The Keychain run of the root's sealing item.
    let keychainRun: String
    /// The placed login-keychain item, deleted by `cleanUp()`.
    let item: KeychainCopy

    /// Seeds a root with one account of `rooms` rooms.
    static func make(rooms count: Int) async throws -> SeededAppRoot {
        try await make(SeedPlan(rooms: count))
    }

    /// Seeds a root with one account as `plan` describes.
    static func make(_ plan: SeedPlan) async throws -> SeededAppRoot {
        let root = try TestScratch.newFolder(named: "seeded-root")
        let time = ManualTimeSource()
        let paths = FabricPaths(root: root)
        let run = "w121-\(UUID().uuidString.prefix(8).lowercased())"
        let namespace = KeychainNamespace.testRun(run)
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let user = try UserId("@seeded:fabric.test")
        let device = try DeviceId("SEEDEDDEV")
        let store = StoreLocation(root: paths, account: account)
        let modules = try AccountComposition.accountModules()
        let storeID = try AccountStoreFile.create(store, modules: modules, creator: .host)
        let key = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        let itemBytes = [1] + storeID.bytes + key + Array(repeating: 0, count: 8)
        let item = KeychainCopy(
            service: namespace.sealingKeyItem(account).service, account: account.rawValue, hex: itemBytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
        try item.place()
        let custodian = KeyCustodian(backend: SystemKeychain(), namespace: namespace, time: time.timeSource)
        let host = HostIdentity()
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: user, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        try await write(store, custodian: custodian, account: account, time: time, projections: false) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        guard case .usable = await StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths).check(account, deadline: .background)
        else {
            item.remove()
            throw AgentRigError.tool("the seeded store's custody check failed")
        }
        let tokens = IssuedTokens(access: AccessToken("seeded-token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        try await write(store, custodian: custodian, account: account, time: time, projections: false) { txn throws(StoreFailure) in
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
            try txn.setLifecycle(.initialized)
        }
        let rooms = try (0..<plan.rooms).map { try RoomId("!seeded\($0):fabric.test") }
        for start in stride(from: 0, to: rooms.count, by: 500) {
            let deltas = try rooms[start..<min(start + 500, rooms.count)].enumerated().map { offset, room in
                try delta(for: room, user: user, members: start + offset == 0 ? plan.membersInFirstRoom : 0)
            }
            let ingest = RoomStateIngest(account: user)
            try await write(store, custodian: custodian, account: account, time: time, projections: true, user: user) { txn throws(StoreFailure) in
                for delta in deltas {
                    _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                        try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                    }
                }
            }
        }
        for (index, room) in rooms.enumerated().reversed() {
            if index == 0, plan.photosAndVoicesInFirstRoom > 0 {
                let count = plan.photosAndVoicesInFirstRoom * 2
                try await seedMessages(count, in: room, roomIndex: index, store: store, custodian: custodian, account: account, time: time, user: user, made: MediaMessage.event)
                try await MediaMessage.cacheThumbnails(of: count, in: paths.account(account).mediaCache)
                continue
            }
            let count = index < plan.largeRooms ? plan.largeRoomMessages : plan.messagesPerRoom
            try await seedMessages(count, in: room, roomIndex: index, store: store, custodian: custodian, account: account, time: time, user: user)
            if index == 0, plan.threadsInFirstRoom > 0 {
                try await seedThreads(plan, in: room, store: store, custodian: custodian, account: account, time: time, user: user)
            }
        }
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        let row = try await registry.create(
            NewRegistration(key: account, userId: user, deviceId: device, homeserver: try HomeserverURL(validating: "https://offline.invalid")))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            item.remove()
            throw AgentRigError.tool("the seeded account's registry row was refused")
        }
        return SeededAppRoot(root: root, keychainRun: run, item: item)
    }

    /// Places `count` messages `made` builds (mixed messages unless given) at the live end of `room` in live sync commits
    /// of 1,000 events; the room of index 0 gets the newest timestamps, so the room list shows the rooms in index order.
    private static func seedMessages(
        _ count: Int, in room: RoomId, roomIndex: Int, store: StoreLocation, custodian: KeyCustodian, account: AccountKey, time: ManualTimeSource,
        user: UserId,
        made: (Int, RoomId, Int64) throws -> BatchEvent = MixedMessage.event
    ) async throws {
        guard count > 0 else {
            return
        }
        let base = 1_700_000_000_000 - Int64(roomIndex) * 100_000_000
        var token = 0
        for start in stride(from: 0, to: count, by: 1_000) {
            let events = try (start..<min(start + 1_000, count)).map { index in
                try made(index, room, base + Int64(index) * 1_000)
            }
            token += 1
            let edges = SyncTimelineEdges(
                limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s\(token)"), epoch: 1)
            let batch = try ServerOrderedBatch(room: room, events: events, arrival: .liveSync, edges: .sync(edges))
            let origin = CommitOrigin.syncBatch(
                TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: UInt8(token % 251), count: 32)))
            try await write(store, custodian: custodian, account: account, time: time, projections: true, user: user, origin: origin) { txn throws(StoreFailure) in
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                    switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                    case .applied: break
                    case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                    }
                }
            }
        }
    }

    /// Places room 0's threads after its messages (ES-B20): every thread's replies first, then the roots, so the roots are
    /// the room's newest messages and the conversation's window shows them all however many replies there are (a reply
    /// may arrive before its root, as over federation, and DC's relations index places it once the root arrives). The
    /// writes keep the relations index, so each root shows its replies bar, and the replies are appended to their
    /// threads' order as the sync merge appends live thread replies (`ThreadOrder.appendLive`).
    private static func seedThreads(
        _ plan: SeedPlan, in room: RoomId, store: StoreLocation, custodian: KeyCustodian, account: AccountKey, time: ManualTimeSource, user: UserId
    ) async throws {
        let base: Int64 = 1_700_000_000_000 + Int64(plan.messagesPerRoom + 1) * 1_000
        var replies: [BatchEvent] = []
        var live: [ThreadLiveReply] = []
        for thread in 0..<plan.threadsInFirstRoom {
            let root = try EventId(ThreadMessage.rootID(thread, in: room))
            for index in 0..<plan.repliesPerThread {
                let reply = try ThreadMessage.reply(index, of: thread, in: room, at: base + Int64(thread * plan.repliesPerThread + index) * 10)
                replies.append(reply)
                live.append(ThreadLiveReply(event: reply.id, root: root))
            }
        }
        let rootsAt = base + Int64(plan.threadsInFirstRoom * plan.repliesPerThread) * 10
        let roots = try (0..<plan.threadsInFirstRoom).map { try ThreadMessage.root($0, in: room, at: rootsAt + Int64($0) * 1_000) }
        var token = 1_000
        for chunk in stride(from: 0, to: replies.count, by: 1_000).map({ Array(replies[$0..<min($0 + 1_000, replies.count)]) }) + [roots] {
            token += 1
            try await placeLive(chunk, in: room, token: token, store: store, custodian: custodian, account: account, time: time, user: user, relations: true)
        }
        let order = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s\(token)"), liveGapSequence: 0)
        let threadReplies = live
        try await write(store, custodian: custodian, account: account, time: time, projections: false) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(threadReplies, batch: order, in: &txn)
        }
    }

    /// Places `events` at the live end of `room` in one live sync commit whose position digest `token` names, with the
    /// room-list projections and, when `relations` says so, the relations index.
    private static func placeLive(
        _ events: [BatchEvent], in room: RoomId, token: Int, store: StoreLocation, custodian: KeyCustodian, account: AccountKey, time: ManualTimeSource,
        user: UserId, relations: Bool
    ) async throws {
        let edges = SyncTimelineEdges(
            limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s\(token)"), epoch: 1)
        let batch = try ServerOrderedBatch(room: room, events: events, arrival: .liveSync, edges: .sync(edges))
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: UInt8(token % 251), count: 32)))
        try await write(store, custodian: custodian, account: account, time: time, projections: true, relations: relations, user: user, origin: origin) {
            txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                case .applied: break
                case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                }
            }
        }
    }

    /// Deletes the login-keychain item.
    func cleanUp() {
        item.remove()
    }

    /// One fenced write of the store with the room-list projections when `projections` says so (and the relations index
    /// before them when `relations` does), stamped with `time`'s current instant.
    private static func write(
        _ store: StoreLocation, custodian: KeyCustodian, account: AccountKey, time: ManualTimeSource, projections: Bool, relations: Bool = false,
        user: UserId? = nil, origin: CommitOrigin = .commandImport(TraceID.random()),
        _ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void
    ) async throws {
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .host, wait: .immediate)
        let registry: ProjectionRegistry =
            if projections, let user {
                try ProjectionRegistry(
                    (relations ? [RelationsIndex(ownUser: user, plaintext: SeededNoPlaintext())] : [])
                        + [RoomSummary(ownUser: user, plaintext: SeededNoPlaintext(), previewWords: words), RoomListOrder(), UnreadCounts(account: user, plaintext: SeededNoPlaintext())])
            } else {
                .empty
            }
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let now = time.continuous.continuousInstant
        _ = try await writer.write(origin, context: CommitContext(attention: .none, now: now, receivedAt: now), body)
        await writer.release()
    }

    /// Preview words.
    private static let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")

    /// The state delta that joins `room` with `user` and `members` other joined members.
    private static func delta(for room: RoomId, user: UserId, members: Int) throws -> RoomDelta {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let others = (0..<members).map { index in
            #"{"event_id":"$\#(local)-member-\#(index)","type":"m.room.member","state_key":"@member\#(index):fabric.test","sender":"@member\#(index):fabric.test","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"Member \#(index)"}}"#
        }
        let events = [
            #"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$\#(local)-name","type":"m.room.name","state_key":"","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"name":"Room \#(local)"}}"#,
            #"{"event_id":"$\#(local)-member","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
        ] + others
        let state = try events.map { TimelineEvent.decode(try JSONDocument.parse(Array($0.utf8)).root, room: .container(room)) }
        return RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [], accountData: [],
            hints: .none)
    }
}

/// No decrypted payloads: the seeded rooms hold only state.
final class SeededNoPlaintext: RelationPlaintextSource {
    /// None.
    init() {}

    /// Not decrypted.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }
}
