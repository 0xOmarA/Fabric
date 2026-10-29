import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// BB-A8's scenario (ES-B16): a Fabric account joined to 300 rooms of nio's user goes offline, nio sends one message
/// into every room, and Fabric reconnects with a room-list view model attached to the owner's change feed. The
/// catch-up response is held at the proxy until the view model shows the 300 rooms as they were, then released;
/// frames are driven at 60 Hz, as the display link drives them, while the catch-up commits.
///
/// It reports what each frame applied, what the catch-up committed, what the list shows at the end, and the longest
/// interval the main actor was unavailable, so the integration suite checks the counts and the budget suite the
/// interval.
enum CatchUpScenario {
    /// The rooms updated while offline.
    static let roomCount = 300

    /// Runs the scenario in `scenario`.
    @MainActor
    static func run(_ scenario: RuntimeScenario) async throws -> CatchUpRun {
        let device = try await scenario.signIn("catchup")
        let bob = try await scenario.instance.registerUser(prefix: "bob")
        let rooms = try await joinedRooms(of: device, createdBy: bob, in: scenario)
        let first = try scenario.processRuntime()
        let firstRun = Task { await first.run() }
        let firstOwner = try await scenario.owner(of: device, in: first)
        let created = Set(rooms)
        try await eventually("Fabric's store lists every room", timeout: .seconds(120)) {
            created.isSubset(of: try await listedRooms(in: firstOwner.readers))
        }
        await first.quit(.terminating)
        await firstRun.value
        let nio = try await NioPeer.start(account: bob, homeserver: scenario.instance.baseURL)
        var expected: [RoomId: String] = [:]
        for (index, room) in rooms.enumerated() {
            let body = "missed while offline \(index)"
            try await nio.sendText(body, to: room)
            expected[room] = body
        }
        await nio.stop()
        try await scenario.proxy.addRule(RuntimeScenario.continuation, .hold(name: "catch-up", until: .release), times: 1)
        let second = try scenario.processRuntime()
        let secondRun = Task { await second.run() }
        let owner = try await scenario.owner(of: device, in: second)
        let frames = PacedFrames()
        let list = RoomListModel(
            own: OwnDevice(user: device.account.userId, device: device.account.deviceId, account: device.account.key), reader: owner.readers, feed: owner.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        try await frames.drive("the list shows its first page", timeout: .seconds(120)) { list.content.items.count == RoomListModel.pageRows }
        while list.content.items.count < roomCount {
            let shown = list.content.items.count
            list.loadMore()
            try await frames.drive("the list shows more than \(shown) rooms", timeout: .seconds(60)) { list.content.items.count > shown }
        }
        try await eventually("the catch-up response is held", timeout: .seconds(60)) { try await scenario.proxy.pending().holds.contains("catch-up") }
        let commits = owner.feed.subscribeToEveryCommit()
        let before = list.statistics
        let monitor = MainActorMonitor()
        monitor.start()
        defer { _ = monitor.stop() }

        _ = try await scenario.proxy.release(name: "catch-up")
        let shows = { (item: RoomListItem) in expected[item.id].map { item.preview == .text(UserText($0)) } ?? false }
        let perFrame: [Int]
        do {
            perFrame = try await frames.drive("every room previews the message sent while offline", timeout: .seconds(300), recording: { list.statistics.applications }) {
                list.content.items.allSatisfy(shows)
            }
        } catch {
            let wrong = list.content.items.filter { !shows($0) }
            throw HarnessFailure.timedOut(
                what: "every room previews the message sent while offline: \(wrong.count) of \(list.content.items.count) rows differ, such as "
                    + wrong.prefix(3).map { "\($0.id.rawValue) showing \(String(describing: $0.preview)) for \(expected[$0.id] ?? "no message")" }.joined(separator: "; "))
        }
        let longestStall = monitor.stop()
        let after = list.statistics
        let catchUpCommits = commits.drain().count
        let previews = Dictionary(uniqueKeysWithValues: list.content.items.map { ($0.id, $0.preview) })
        await second.quit(.terminating)
        await secondRun.value
        return CatchUpRun(
            applicationsPerFrame: perFrame, applications: after.applications - before.applications,
            reads: after.readsStarted - before.readsStarted, recordsDrained: after.recordsDrained - before.recordsDrained,
            catchUpCommits: catchUpCommits, previews: previews, expected: expected, longestMainActorStall: longestStall)
    }

    /// Creates `roomCount` rooms as `bob`, inviting the device's user, and joins each as that user, at the server.
    /// The creations run one after another (tuwunel refuses concurrent creations by one user), the joins eight at a
    /// time.
    private static func joinedRooms(of device: RuntimeDevice, createdBy bob: TestAccount, in scenario: RuntimeScenario) async throws -> [RoomId] {
        let http = HarnessHTTP(baseURL: scenario.instance.baseURL)
        var rooms: [RoomId] = []
        for index in 0..<roomCount {
            let created = try await http.send(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/createRoom",
                    body: ["name": .string("Catch-up \(index)"), "preset": "private_chat", "invite": .array([.string(device.user.userID.rawValue)])]),
                bearer: bob.accessToken
            ).requiring(status: 200..<300, path: "createRoom")
            rooms.append(try created.document().root.decode(RoomId.self, at: "room_id"))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, room) in rooms.enumerated() {
                if index >= 8 {
                    try await group.next()
                }
                group.addTask {
                    _ = try await http.send(
                        RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), bearer: device.user.accessToken
                    ).requiring(status: 200..<300, path: "join")
                }
            }
            try await group.waitForAll()
        }
        return rooms
    }

    /// The rooms of the store's room list. The scenario waits for the rooms it created to be among them rather than
    /// for a row count, because the server also joins the user to rooms of its own (tuwunel's admin room).
    private static func listedRooms(in readers: ReaderPool) async throws -> Set<RoomId> {
        let page = try await RoomListPages(reader: RepositoryReader(readers: readers, area: .roomList, migrations: .empty))
            .firstPage(limit: try PageLimit(500))
        return Set(page.value.items.map(\.room))
    }
}

/// What one run of the catch-up scenario observed.
struct CatchUpRun: Sendable {
    /// The view model's applications in each frame of the catch-up, in order.
    let applicationsPerFrame: [Int]
    /// Applications during the catch-up.
    let applications: Int
    /// Reader hops during the catch-up.
    let reads: Int
    /// Commit records the view model drained during the catch-up.
    let recordsDrained: Int
    /// Commits the owner published during the catch-up.
    let catchUpCommits: Int
    /// Each room's preview at the end.
    let previews: [RoomId: RoomPreview]
    /// The message nio sent into each room.
    let expected: [RoomId: String]
    /// The longest interval the main actor could not run a heartbeat.
    let longestMainActorStall: Duration
}

/// A frame scheduler paced like a 60 Hz display link: a frame runs at most every 16.7 ms, and only while some client
/// asked for one, as `FrameScheduler` behaves.
@MainActor
final class PacedFrames: FrameScheduling {
    /// The display's frame interval.
    static let interval = Duration.nanoseconds(16_666_667)

    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
    }

    /// Runs frames on the display's cadence until `done` holds, failing with `HarnessFailure.timedOut` naming `what`
    /// once `timeout` has passed or the task is cancelled.
    func drive(_ what: String, timeout: Duration, until done: () -> Bool) async throws(HarnessFailure) {
        _ = try await drive(what, timeout: timeout, recording: { 0 }, until: done)
    }

    /// Runs frames on the display's cadence until `done` holds; returns, for each frame run, how much `counter` grew.
    ///
    /// The loop runs on the main actor, so it ends at its deadline and at the first cancellation (a test's time limit
    /// cancels the test): a loop that went on with every sleep failing at once would hold the main actor for the rest
    /// of the process, and every test waiting for it, and every server slot those tests hold, would wait with it.
    func drive(_ what: String, timeout: Duration, recording counter: () -> Int, until done: () -> Bool) async throws(HarnessFailure) -> [Int] {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        var deadline = clock.now
        var growth: [Int] = []
        while !done() {
            guard clock.now < end else {
                throw .timedOut(what: what)
            }
            deadline = deadline.advanced(by: Self.interval)
            do {
                try await clock.sleep(until: deadline)
            } catch {
                /* sleep only throws CancellationError */
                throw .timedOut(what: "\(what) (cancelled)")
            }
            guard !pending.isEmpty else {
                continue
            }
            let before = counter()
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
            growth.append(counter() - before)
        }
        return growth
    }
}

/// Measures how long the main actor is unavailable: a heartbeat on the main actor wakes every 2 ms and records the
/// longest time between two of its runs (the backbone's main run-loop observer, 6.2, as a test can host it).
@MainActor
final class MainActorMonitor {
    /// The heartbeat.
    private var heartbeat: Task<Void, Never>?
    /// The longest interval seen.
    private var longest = Duration.zero

    /// A monitor not yet started.
    init() {}

    /// Starts the heartbeat.
    func start() {
        heartbeat = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await clock.sleep(for: .milliseconds(2))
                let now = clock.now
                if let self, now - last > self.longest {
                    self.longest = now - last
                }
                last = now
            }
        }
    }

    /// Stops the heartbeat and returns the longest interval.
    func stop() -> Duration {
        heartbeat?.cancel()
        heartbeat = nil
        return longest
    }
}
