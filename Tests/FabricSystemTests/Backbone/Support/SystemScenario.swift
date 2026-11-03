import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization

/// tuwunel behind the fault proxy and one test root shared by `FabricHost` processes (backbone 1.5; PN 4.4): the
/// starting point of every backbone system test.
///
/// Every host of the scenario runs on the same root and the same notification-center file, as the two roles of the
/// one bundle do; accounts are signed in through a host (`provision`) with the proxy as their homeserver, so every
/// request a host makes passes the proxy, while nio peers and the test's own requests go to tuwunel directly.
/// Teardown closes every host's lifeline (killing what does not quit), stops the peers, the proxy and the server, and
/// keeps the server's folder when the body failed.
///
/// This is the fixture of the system tests that still run on the system clocks; they move to `ProcessRig` (real
/// processes on manual clocks, a `ServerFarm` tenant, one timeline) or to `HostRig` (in process) as run-17's
/// S-REAL-PROCESS and S-PORT-REST port them, and the fixture goes with the last of them.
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

    /// Waits until the server lists `account`'s device keys (its owner ran the first key upload).
    func waitForDeviceKeys(of account: SystemAccount, timeout: Duration = .seconds(60)) async throws {
        let user = account.user
        try await eventually("the device keys of \(user.userID.rawValue) are published", timeout: timeout, interval: .milliseconds(100)) {
            let response = try await instance.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.userID.rawValue): []]]),
                as: user
            ).requiring(status: 200..<300, path: "keys/query")
            let devices = try response.document().root.member("device_keys").member(JSONKey(user.userID.rawValue))
            return devices[JSONKey(user.deviceID.rawValue)] != nil
        }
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
