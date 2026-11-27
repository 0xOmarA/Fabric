internal import AppKit
internal import FabricCore
package import Foundation
internal import Network
internal import Synchronization

/// The acceptance driver's in-app backend: a Unix socket on which a test copy of the bundle answers the driver's
/// requests itself (`SuiteDriverCommands`), because macOS gives an outside Accessibility client none of the app's
/// windows while the login session is locked.
///
/// The socket can read what the window shows and press any control of the app, and it is compiled into the build a
/// person runs, so it opens only when every one of these holds; the listener checks all but the first itself:
/// 1. the app read the setting at all, which only a bundle carrying the suite mark (`FabricTestSuite` in its
///    `Info.plist`) does, on a data root of its own (`AppLaunchOptions.read`, `SuiteDriverChoice`);
/// 2. the bundle it runs from carries the suite mark;
/// 3. the bundle's identifier is not one a person runs (the release or the development channel's: a test copy runs
///    under its instance's own identifier), and the data root is not a channel's default one, so a wrong key in a
///    plist is never enough on its own;
/// 4. the socket's path fits a Unix socket address and lies strictly inside that data root and outside its account
///    directories (`accounts/`); its folder is created with mode 700 when missing, and a file already at the path is
///    removed only when it is a socket;
/// 5. the socket is set to mode 600 when the listener is ready, and every connection before that is closed unanswered.
///
/// The first request that reads or acts on the accessibility tree tells the application an assistive client reads it,
/// as VoiceOver does, and is answered once SwiftUI has built the tree of its hosted content
/// (`SuiteDriverCommands.prepare`); until such a request, the test copy runs as it would with no client.
///
/// A request is one line of JSON, `{"argv": ["tree", "<pid>", "60"]}`; the answer is one line,
/// `{"status": 0, "out": "...", "err": ""}`, and the connection closes. Each request runs on the main thread in the
/// order it arrived; an action that follows its answer runs in the main queue's next turn, so the next request sees
/// what it did.
///
/// ```swift
/// let driver = try SuiteDriverListener.start(socket: socket, root: root, bundle: .main)
/// withExtendedLifetime(driver) { application.run() }
/// ```
package final class SuiteDriverListener: Sendable {
    /// Why the listener did not start.
    package enum Refusal: Error, Equatable, Sendable {
        /// The bundle is not a test copy: it lacks the suite mark.
        case notATestCopy
        /// The bundle runs under an identifier a person runs (the release or development channel's).
        case personalIdentity
        /// The data root is a real channel's default one, where a person's data lives.
        case defaultDataRoot
        /// The socket's path is not strictly inside the data root, or lies in an account directory.
        case outsideDataRoot
        /// The socket's path is longer than a Unix socket address holds.
        case pathTooLong
        /// A file that is not a socket stands at the path.
        case pathTaken
        /// The socket could not be created or bound.
        case cannotListen
    }

    /// The `Info.plist` key of a test copy, which `scripts/bundle.sh --suite` writes.
    package static let suiteKey = "FabricTestSuite"
    /// The longest request read.
    static let requestLimit = 1 << 20
    /// The longest socket path a Unix socket address holds (`sun_path`, less its terminating zero).
    package static let longestSocketPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// The listener.
    private let listener: NWListener
    /// The queue the listener and its connections run on.
    private let queue: DispatchQueue
    /// The socket's path.
    package let socket: URL

    /// Starts listening at `socket` inside `root` for `bundle`'s app, answering over the process's application and
    /// switching `attention`'s stand-in, if it has one; refuses as `Refusal` says.
    @MainActor
    package static func start(socket: URL, root: URL, bundle: Bundle, attention: AttentionReading = .observed) throws(Refusal) -> SuiteDriverListener {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            throw .notATestCopy
        }
        guard !Channel.real.map(\.bundleIdentifier).contains(bundle.bundleIdentifier ?? "") else {
            throw .personalIdentity
        }
        let listener = try SuiteDriverListener(socket: socket, root: root, attention: attention)
        BuiltMenus.keeping = true
        SuiteClicks.start()
        return listener
    }

    /// A listener at `socket` inside `root`, already accepting; `start` checks the bundle first.
    @MainActor
    init(socket: URL, root: URL, attention: AttentionReading) throws(Refusal) {
        let base = root.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let defaults = Channel.real.compactMap { try? FabricPaths.standard(for: $0).root.path(percentEncoded: false) }
            .map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        guard !defaults.contains(prefix) else {
            throw .defaultDataRoot
        }
        let path = socket.path(percentEncoded: false)
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.hasPrefix(prefix), path.count > prefix.count, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
            !path.dropFirst(prefix.count).hasPrefix("accounts/")
        else {
            throw .outsideDataRoot
        }
        guard path.utf8.count <= Self.longestSocketPath else {
            throw .pathTooLong
        }
        let files = FileManager.default
        do {
            try files.createDirectory(at: socket.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw .cannotListen
        }
        if let type = try? files.attributesOfItem(atPath: path)[.type] as? FileAttributeType {
            guard type == .typeSocket else {
                throw .pathTaken
            }
            try? files.removeItem(atPath: path)
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .cannotListen
        }
        self.socket = socket
        let queue = DispatchQueue(label: "app.fabric.suite-driver")
        self.queue = queue
        let pid = ProcessInfo.processInfo.processIdentifier
        let restricted = Restricted()
        // Pictures (`picture`) go beside the socket, strictly inside the data root and outside its account directories.
        let pictures = socket.deletingLastPathComponent()
        let listener = self.listener
        listener.newConnectionHandler = { connection in
            guard restricted.flag.withLock({ $0 }) else {
                connection.cancel()
                return
            }
            connection.start(queue: queue)
            Self.receive(on: connection, buffer: Data(), pid: pid, attention: attention, pictures: pictures)
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard Self.restrict(path) else {
                    Log.platform.error("the suite driver's socket could not be set to mode 600; it closes")
                    listener.cancel()
                    return
                }
                restricted.flag.withLock { $0 = true }
            case .failed(let error):
                Log.platform.error("the suite driver's socket failed: \(cases: error)")
            case .setup, .waiting, .cancelled: break
            @unknown default: break
            }
        }
        listener.start(queue: queue)
        Log.platform.notice("the suite driver listens in the data root")
    }

    /// Stops listening and removes the socket.
    package func stop() {
        listener.cancel()
        try? FileManager.default.removeItem(at: socket)
    }

    /// Sets the socket at `path` to mode 600; false when it could not.
    private static func restrict(_ path: String) -> Bool {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            return true
        } catch {
            return false
        }
    }

    /// Reads one request line from `connection`, after the bytes already in `buffer`, and answers it.
    private static func receive(on connection: NWConnection, buffer: Data, pid: pid_t, attention: AttentionReading, pictures: URL) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                handle(buffer[buffer.startIndex..<end], on: connection, pid: pid, attention: attention, pictures: pictures)
            } else if complete || error != nil || buffer.count > requestLimit {
                handle(buffer, on: connection, pid: pid, attention: attention, pictures: pictures)
            } else {
                receive(on: connection, buffer: buffer, pid: pid, attention: attention, pictures: pictures)
            }
        }
    }

    /// Answers the request `line` on the main thread and sends the answer.
    private static func handle(_ line: Data, on connection: NWConnection, pid: pid_t, attention: AttentionReading, pictures: URL) {
        let argv = ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["argv"] as? [String] ?? []
        let readsTree = argv.count >= 2 && SuiteDriverCommands.treeCommands.contains(argv[0]) && argv[1] == String(pid)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let answer = {
                    let outcome = SuiteDriverCommands.answer(argv, pid: pid, attention: attention, pictures: pictures) { NSApplication.shared }
                    send(outcome.answer, on: connection)
                    if let then = outcome.then {
                        // On a run-loop turn of its own, not a job of the main queue: the quit event the copy sends
                        // itself reaches `terminate:` on the sending stack, and a quit begun inside a main-queue job
                        // waits for a main-actor reply that cannot run (`RunLoopQuitTurn`).
                        RunLoopQuitTurn().start(then)
                    }
                }
                if readsTree {
                    SuiteDriverCommands.prepare(NSApplication.shared) { _ in answer() }
                } else {
                    answer()
                }
            }
        }
    }

    /// Sends `answer` as one JSON line and closes the connection.
    private static func send(_ answer: SuiteDriverCommands.Answer, on connection: NWConnection) {
        let object: [String: Any] = ["status": Int(answer.status), "out": answer.out, "err": answer.err]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"status\":4}".utf8)
        data.append(UInt8(ascii: "\n"))
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Whether the socket is at mode 600 yet, shared by the listener's handlers.
private final class Restricted: Sendable {
    /// True once the socket is at mode 600.
    let flag = Mutex(false)
}
