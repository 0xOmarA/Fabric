import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization
import Testing

/// tuwunel behind the fault proxy and one test root shared by `FabricHost` processes (backbone 1.5; PN 4.4): the
/// starting point of every backbone system test.
///
/// Every host of the scenario runs on the same root and the same notification-center file, as the two roles of the
/// one bundle do; accounts are signed in through a host (`provision`) with the proxy as their homeserver, so every
/// request a host makes passes the proxy, while nio peers and the test's own requests go to tuwunel directly.
/// Teardown closes every host's lifeline (killing what does not quit), stops the peers, the proxy and the server, and
/// keeps the server's folder when the body failed.
///
/// This is the fixture of the system tests that still run on the system clocks (PN's, the agent role's and the app
/// role's); they move to `ProcessRig` (real processes on manual clocks, a `ServerFarm` tenant, one timeline), to
/// `OwnedServerProcessRig` (the same over a server of its own, for a configuration the farm does not share) or to
/// `HostRig` (in process), and the fixture goes with the last of them. Every helper that works on a scenario lives in
/// this file, so it goes with it too.
///
/// ```swift
/// try await SystemScenario.with { scenario in
///     let agent = try await scenario.launch(.agent)
///     let account = try await scenario.signIn("alice", through: agent)
/// }
/// ```
final class SystemScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy every host request goes through.
    let proxy: FaultProxy
    /// The data root of every host.
    let root: URL
    /// The shared notification-center journal.
    let center: URL
    /// Where host logs and host temporary folders go.
    let folder: URL
    /// Which `FabricHost` executable the hosts run.
    let binary: HostBinary
    /// The hosts started so far.
    private let hosts = Mutex<[SystemHost]>([])
    /// The peers started so far.
    private let peers = Mutex<[NioPeer]>([])

    /// Runs `body` against a fresh server of `variant`, a proxy and a root, with hosts running `binary`, and tears
    /// everything down.
    static func with<Result: Sendable>(
        proxyClock: ProxyClock = .real, variant: InstanceVariant = InstanceVariant(suite: "system"), binary: HostBinary = .built,
        _ body: @Sendable (SystemScenario) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: proxyClock)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let outcome: Swift.Result<Result, any Error>
        do {
            let scenario = try await SystemScenario(instance: instance, proxy: proxy, binary: binary)
            do {
                outcome = .success(try await body(scenario))
            } catch {
                outcome = .failure(error)
            }
            await scenario.tearDown()
        } catch {
            outcome = .failure(error)
        }
        await proxy.stop()
        switch outcome {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try outcome.get()
    }

    /// A scenario over a started server and proxy, with a fresh root.
    private init(instance: TuwunelInstance, proxy: FaultProxy, binary: HostBinary) async throws {
        self.instance = instance
        self.proxy = proxy
        self.binary = binary
        root = try TestScratch.newFolder(named: "root")
        center = root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory)
        folder = try await HarnessPool.shared.allocateDirectory(suite: "fabric-host")
    }

    /// The homeserver as the hosts know it: the proxy.
    var homeserver: URL {
        proxy.url
    }

    /// Starts a host of `role` on the root.
    func launch(_ role: HostRoleArgument, crashPoints: [CrashPointRule] = [], arguments: [String] = []) async throws -> SystemHost {
        let index = hosts.withLock { $0.count }
        let host = try await SystemHost.launch(
            role: role, root: root, center: center, folder: folder, name: "fabric-host-\(index)-\(role.rawValue)", crashPoints: crashPoints,
            arguments: arguments, binary: binary)
        hosts.withLock { $0.append(host) }
        return host
    }

    /// Another Mac: a data root of its own (its own registry, stores, keychain file and notification center) on the same
    /// server, for tests of one user on several devices (W12.5).
    func anotherMac(named name: String) throws -> TestMac {
        let root = try TestScratch.newFolder(named: name)
        return TestMac(root: root, center: root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory))
    }

    /// Starts a host of `role` on `mac`'s root; torn down with the scenario's other hosts.
    func launch(_ role: HostRoleArgument, on mac: TestMac, crashPoints: [CrashPointRule] = [], arguments: [String] = []) async throws -> SystemHost {
        let index = hosts.withLock { $0.count }
        let host = try await SystemHost.launch(
            role: role, root: mac.root, center: mac.center, folder: folder, name: "fabric-host-\(index)-\(role.rawValue)", crashPoints: crashPoints,
            arguments: arguments, binary: binary)
        hosts.withLock { $0.append(host) }
        return host
    }

    /// Registers a user at the server and signs its device in as an account of the root through `host`, with
    /// `homeserver` (the proxy unless given) as the account's homeserver.
    func signIn(_ prefix: String, through host: SystemHost, homeserver: URL? = nil) async throws -> SystemAccount {
        let user = try await instance.registerUser(prefix: prefix)
        return try await host.provision(user, homeserver: homeserver ?? self.homeserver)
    }

    /// Registers a user and starts a nio peer logged in as it, against the server directly, with EI's peer extensions
    /// (`ext_ei_rotate` and the others of `Tests/Peers/EI`) and the Olm capture of `CipherCapture`.
    func peer(_ prefix: String) async throws -> NioPeer {
        let user = try await instance.registerUser(prefix: prefix)
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let peer = try await NioPeer.start(
            account: user, homeserver: instance.baseURL, extensions: [extensions, try CipherCapture.extensionFolder(in: folder)])
        peers.withLock { $0.append(peer) }
        return peer
    }

    /// Joins `room` as `account`'s user directly at the server.
    func join(_ room: RoomId, as account: SystemAccount) async throws {
        try await join(room, user: account.user)
    }

    /// Joins `room` as `user` directly at the server.
    func join(_ room: RoomId, user: TestAccount) async throws {
        _ = try await instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: user)
            .requiring(status: 200..<300, path: "join")
    }

    /// Waits until `account`'s host has published its device keys, then checks that the server lists them. Each step
    /// waits on a request, never on a timer:
    ///
    /// - a hold rule named for the account (`times: 1`) catches the host's next `POST /keys/upload`, which carries the
    ///   account's token (the host is provisioned with the test's token);
    /// - the proxy's log is read once: when every upload logged since the last look reached the proxy before the rule
    ///   (none carries the hold), the rule is removed, and an upload it caught meanwhile is waited for and let go;
    ///   when one carries the hold, or none came yet, the wait is for the hold to catch the answer, which is then let
    ///   go and the rule removed;
    /// - the uploads since the last look are awaited until the proxy finished them; one answered 200 ends the wait,
    ///   and otherwise the same steps wait for the next upload.
    ///
    /// A single `/keys/query` read must then list the device.
    func waitForDeviceKeys(of account: SystemAccount) async throws {
        let user = account.user
        let hold = "device-keys-\(user.userID.rawValue)"
        let path = "/_matrix/client/v3/keys/upload"
        let isUpload: @Sendable (ProxyLogEntry) -> Bool = { $0.method == "POST" && $0.path == path && $0.accessToken == user.accessToken }
        var since = 0
        while true {
            let rule = try await proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/upload$", token: user.accessToken), .hold(name: hold, until: .release), times: 1)
            let logged = try await proxy.log(since: since).filter(isUpload)
            if !logged.isEmpty, !logged.contains(where: { $0.faults.contains("hold") }) {
                try await proxy.removeRule(rule)
                if try await proxy.log(since: since).contains(where: { isUpload($0) && $0.faults.contains("hold") }) {
                    try await proxy.awaitPending(.holdsNamed(hold), .atLeast(1))
                    _ = try await proxy.release(name: hold)
                }
            } else {
                try await proxy.awaitPending(.holdsNamed(hold), .atLeast(1))
                _ = try await proxy.release(name: hold)
                try await proxy.removeRule(rule)
            }
            let answered = try await proxy.finishedLog(since: since, where: isUpload)
            if answered.contains(where: { $0.status == 200 }) {
                break
            }
            since = (answered.map(\.index).max() ?? since - 1) + 1
        }
        let response = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.userID.rawValue): []]]),
            as: user
        ).requiring(status: 200..<300, path: "keys/query")
        let devices = try response.document().root.member("device_keys").member(JSONKey(user.userID.rawValue))
        try #require(devices[JSONKey(user.deviceID.rawValue)] != nil, "the server lists the device keys of \(user.userID.rawValue)")
    }

    /// A room `peer` created (encrypted when asked) with `account` invited and joined, once `account`'s device keys
    /// are published, and synced by the peer so it knows the device.
    func sharedRoom(_ account: SystemAccount, with peer: NioPeer, encryption: RoomEncryption) async throws -> RoomId {
        try await waitForDeviceKeys(of: account)
        let room = try await peer.createRoom(name: "Shared", encryption: encryption, invite: [account.user.userID])
        try await join(room, as: account)
        try await peer.syncOnce()
        return room
    }

    /// Every event of `room` the server returns to `user`, paginating `/messages` backwards from the newest, oldest
    /// first.
    func serverMessages(in room: RoomId, as user: TestAccount) async throws -> [JSONView] {
        var events: [JSONView] = []
        var from: String?
        while true {
            var query = ["dir": "b", "limit": "100"]
            query["from"] = from
            let response = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: user
            ).requiring(status: 200..<300, path: "messages")
            let root = try response.document().root
            let chunk = try root.member("chunk").elements()
            events.append(contentsOf: chunk)
            guard !chunk.isEmpty, let end = try? root.decode(String.self, at: "end"), end != from else {
                return events.reversed()
            }
            from = end
        }
    }

    /// Stops every host and peer. The hosts' lifelines all close before any exit is awaited
    /// (`JSONLinePeer.stop(together:)`): an agent host standing by on the app host's `app.lock` quits only once the
    /// app has, so stopping the hosts one by one in launch order (agent first) would wait for the agent for good.
    private func tearDown() async {
        await JSONLinePeer.stop(together: hosts.withLock { $0 }.map(\.channel))
        for peer in peers.withLock({ $0 }) {
            await peer.stop()
        }
    }
}

/// Rooms the system tests build at the server directly.
extension SystemScenario {

    /// A room `creator` creates at the server with `invitee` invited.
    func createRoom(named name: String, by creator: TestAccount, inviting invitee: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name), "invite": [.string(invitee.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        return try created.document().root.decode(RoomId.self, at: "room_id")
    }
}

extension SystemScenario {
    /// Adds `count` state events of `type` (with state keys `0`, `1`, ...) of `size` bytes each to `room` as
    /// `creator`; `m.space.child` is among the skeleton's state types, the default type is not. Returns the events in
    /// the order sent, so a test can wait for the last one to be placed rather than for any event of the room.
    @discardableResult
    func fillState(of room: RoomId, by creator: TestAccount, count: Int, size: Int, type: String = "org.fabric.test.heavy") async throws
        -> [EventId]
    {
        let blob = String(repeating: "x", count: size)
        var events: [EventId] = []
        for index in 0..<count {
            let response = try await instance.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/\(index)",
                    body: ["via": ["fabric.test"], "blob": .string(blob)]),
                as: creator
            ).requiring(status: 200..<300, path: "state")
            events.append(try response.document().root.decode(EventId.self, at: "event_id"))
        }
        return events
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
}

extension SystemScenario {
    /// The index of the proxy's next logged request: a mark for later reads (`FaultProxy.logMark()`).
    func logMark() async throws -> Int {
        try await proxy.logMark()
    }
}

/// The rooms and traffic of BB-A22 that the opt-in agent-bundle suites still build on a `SystemScenario`.
enum CatchUpRooms {
    /// `count` rooms `creator` creates with `user` invited and joined, one at a time (tuwunel refuses some room
    /// creations of one user made in parallel).
    static func create(_ count: Int, scenario: SystemScenario, creator: TestAccount, user: TestAccount) async throws -> [RoomId] {
        try await parallel(count, width: 1) { index in
            let room = try await scenario.createRoom(named: "catch-up \(index)", by: creator, inviting: user)
            try await scenario.join(room, user: user)
            return room
        }
    }

    /// `creator` sends `count` messages `room <i> message <k>` to each of `rooms`, eight rooms at a time.
    static func send(_ count: Int, to rooms: [RoomId], scenario: SystemScenario, creator: TestAccount) async throws {
        _ = try await parallel(rooms.count, width: 8) { index in
            for message in 0..<count {
                _ = try await scenario.instance.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(rooms[index].rawValue)/send/m.room.message/catchup-\(index)-\(message)",
                        body: ["msgtype": "m.text", "body": .string("room \(index) message \(message)")]),
                    as: creator
                ).requiring(status: 200..<300, path: "send")
            }
            return rooms[index]
        }
    }

    /// Runs `body` for `0..<count` with `width` at a time; returns the results in index order.
    private static func parallel<Value: Sendable>(_ count: Int, width: Int, _ body: @escaping @Sendable (Int) async throws -> Value) async throws -> [Value] {
        var results: [Int: Value] = [:]
        try await withThrowingTaskGroup(of: Indexed<Value>.self) { group in
            var next = 0
            while next < min(width, count) {
                let index = next
                group.addTask { Indexed(index: index, value: try await body(index)) }
                next += 1
            }
            while let finished = try await group.next() {
                results[finished.index] = finished.value
                if next < count {
                    let launched = next
                    group.addTask { Indexed(index: launched, value: try await body(launched)) }
                    next += 1
                }
            }
        }
        return (0..<count).compactMap { results[$0] }
    }

    /// The timelines of `rooms`.
    static func timelines(of rooms: [RoomId], account: SystemAccount, through host: SystemHost) async throws -> [[TimelineEntry]] {
        var timelines: [[TimelineEntry]] = []
        for room in rooms {
            timelines.append(try await host.timeline(of: room, account: account.key))
        }
        return timelines
    }
}

/// A result of the parallel builder with the index it belongs to.
private struct Indexed<Value: Sendable>: Sendable {
    /// The index.
    let index: Int
    /// The result.
    let value: Value
}

/// Another Mac's data root and notification center.
struct TestMac: Sendable {
    /// The data root.
    let root: URL
    /// The shared notification-center journal of its hosts.
    let center: URL
}

/// Which `FabricHost` executable a scenario's hosts run.
enum HostBinary: Sendable, Equatable {
    /// The one the build made (`HostExecutable`).
    case built
    /// A copy at this path, such as one placed inside the audit bundle so its `OSLogPreferences` apply (BB-A17).
    case at(URL)

    /// The executable's location.
    func url() throws -> URL {
        switch self {
        case .built: try HostExecutable.url()
        case .at(let url): url
        }
    }
}
