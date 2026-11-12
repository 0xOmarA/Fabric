import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricWork
import Testing

/// A launched window whose account another process keeps (a foreign holder of the account's lease, as a frozen agent
/// keeps it): the window, its session and the account's inbox are the production ones, but this process never owns the
/// account, so nothing imports what the window records. A test of the window's wiring reads the commands it recorded
/// from the inbox once the window's tasks returned (`commandsSettled()`), and their number is exact: the window's own
/// task root is their only producer, and no owner takes any of them away. What the owner does with a command is the
/// owner's tests' (FabricWorkTests' import, FabricSyncTests' sends) and the one composition test of each chain.
///
/// ```swift
/// let bench = try await WindowBench.launch(rooms: 1, messages: 1)
/// bench.window.perform(.markAsRead)
/// await bench.open.commandsSettled()
/// let marks = try await bench.commands(of: MarkRoomReadCommand.self)
/// await bench.close()
/// ```
@MainActor
struct WindowBench {
    /// The launched window.
    let open: OpenWindow
    /// The foreign holder of the account's lease, until released.
    private let holder: HeldHolder

    /// The window.
    var window: MainWindowController {
        open.window
    }

    /// The shown account's session.
    var session: AccountSession {
        open.session
    }

    /// The scene.
    var scene: AppScene {
        open.scene
    }

    /// Launches as `OpenWindow.launch` does (the account a guest when `access` says so, `prepare` writing what else the
    /// store should hold) with the account's lease held by a foreign process from before the launch, and returns once
    /// the app waits for that holder to yield (`observing(.waitingForYield)`), which only the test ends.
    static func launch(
        rooms count: Int, messages: Int = 0, space: String? = nil, spaceChildren: [Int] = [], extra: [SceneMessage] = [], state: [Int: [SceneState]] = [:],
        access: TokenAccess = .member, sourceLocation: SourceLocation = #_sourceLocation,
        prepare: (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> WindowBench {
        let held = HeldHolder()
        let open = try await OpenWindow.launch(
            rooms: count, messages: messages, space: space, spaceChildren: spaceChildren, extra: extra, access: access, state: state
        ) { scene, account in
            try await prepare(scene, account)
            held.holder = try await scene.holdLeaseAsForeignProcess(of: account.key)
        }
        _ = try #require(held.holder, sourceLocation: sourceLocation)
        let coordinator = try #require(open.composition.process?.runtime.coordinator, sourceLocation: sourceLocation)
        let account = open.account.key
        await open.scene.settle(
            untilAsync: { await coordinator.state(of: account) == .observing(.waitingForYield) }, sourceLocation: sourceLocation)
        return WindowBench(open: open, holder: held)
    }

    /// The kinds of the commands in the account's inbox, oldest first.
    func commandKinds() async throws -> [String] {
        try await entries().map(\.kind.rawValue)
    }

    /// The payloads of the inbox's commands of `Payload`'s kind, oldest first.
    func commands<Payload: CommandPayload>(of payload: Payload.Type) async throws -> [Payload] {
        try await entries().filter { $0.kind.rawValue == Payload.kind.rawValue }.map { row in
            try Payload(json: try CommandEnvelope.decode(row.envelope).payload)
        }
    }

    /// Every inbox row, oldest first; an unreadable one fails the test, since the window writes only readable rows.
    private func entries() async throws -> [InboxRow] {
        let inbox = try await RoomSettingsFollowCompositionTests.inbox(of: open)
        return try await inbox.entries(limit: 1_000).map { entry in
            guard case .readable(let row) = entry else {
                throw WindowBenchError.unreadableRow
            }
            return row
        }
    }

    /// Lets the holder go: the app's acquisition goes on by itself from now on, so the app owns the account and its
    /// owner imports what the window recorded. Only the first call lets anything go.
    func releaseHolder() {
        guard let released = holder.holder else {
            return
        }
        holder.holder = nil
        open.scene.release(released)
    }

    /// Lets the holder go if it still holds, then quits the app: the app's acquisition waits on the holder's lock, which
    /// only its release ends, so the quit could not end the run while it is held.
    func close() async {
        releaseHolder()
        await open.close()
    }
}

/// The foreign holder a bench's preparation took, handed out of the preparation's closure, until the bench releases it.
@MainActor
private final class HeldHolder {
    /// The holder, once taken and until released.
    var holder: ForeignLeaseHolder?

    /// Nothing held yet.
    init() {}
}

/// Why a bench's inbox could not be read as the window wrote it.
enum WindowBenchError: Error {
    /// A row of the inbox could not be decoded or unsealed.
    case unreadableRow
}
