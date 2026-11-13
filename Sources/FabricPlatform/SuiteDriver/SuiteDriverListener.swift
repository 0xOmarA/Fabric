internal import AppKit
internal import FabricCore
package import Foundation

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
/// 4. the socket's path fits a socket address and lies strictly inside that data root and outside its account
///    directories (`accounts/`); its folder is created with mode 700 when missing, and a file already at the path is
///    removed only when it is a socket;
/// 5. the socket is set to mode 600 before the first connection is accepted;
/// 6. each connection is answered only when the kernel says its peer runs as this process's own user
///    (`getpeereid`), whatever the file modes; any other is closed unanswered.
///
/// A request is one line of JSON, `{"argv": ["tree", "<pid>", "60"]}`; the answer is one line,
/// `{"status": 0, "out": "...", "err": ""}`, and the connection closes. Each request runs on the main thread in the
/// order it arrived; an action that follows its answer runs in the main queue's next turn, so the next request sees
/// what it did. Connections are accepted on a thread of the listener's own and each is read on a thread of its own.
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
        /// The data root is a channel's default one, where a person's data lives.
        case defaultDataRoot
        /// The socket's path is not strictly inside the data root, or lies in an account directory.
        case outsideDataRoot
        /// The socket's path does not fit a Unix socket address.
        case pathTooLong
        /// A file that is not a socket stands at the path.
        case pathTaken
        /// The socket could not be created, bound or restricted.
        case cannotListen
    }

    /// The `Info.plist` key of a test copy, which `scripts/bundle.sh --suite` writes.
    package static let suiteKey = "FabricTestSuite"
    /// The longest request read.
    static let requestLimit = 1 << 20

    /// The listening socket's descriptor.
    private let descriptor: Int32
    /// The socket's path.
    package let socket: URL

    /// Starts listening at `socket` inside `root` for `bundle`'s app, answering this process's own user only, over the
    /// process's application; refuses as `Refusal` says.
    @MainActor
    package static func start(socket: URL, root: URL, bundle: Bundle) throws(Refusal) -> SuiteDriverListener {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            throw .notATestCopy
        }
        guard !Channel.allCases.map(\.bundleIdentifier).contains(bundle.bundleIdentifier ?? "") else {
            throw .personalIdentity
        }
        return try SuiteDriverListener(socket: socket, root: root, owner: getuid())
    }

    /// A listener at `socket` inside `root` that answers peers running as the user `owner`, already accepting;
    /// `start` checks the bundle first and gives this process's own user.
    @MainActor
    package init(socket: URL, root: URL, owner: uid_t) throws(Refusal) {
        let base = root.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let defaults = Channel.allCases.compactMap { try? FabricPaths.standard(for: $0).root.path(percentEncoded: false) }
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
        guard path.utf8.count <= SuiteDriverSocket.longestPath else {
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
        let listening: Int32
        do {
            listening = try SuiteDriverSocket.listen(at: path)
        } catch {
            throw .cannotListen
        }
        do {
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch {
            SuiteDriverSocket.close(listening)
            try? files.removeItem(atPath: path)
            throw .cannotListen
        }
        descriptor = listening
        self.socket = socket
        let pid = ProcessInfo.processInfo.processIdentifier
        Thread.detachNewThread {
            while let connection = SuiteDriverSocket.accept(listening) {
                Self.take(connection, owner: owner, pid: pid)
            }
        }
        Log.platform.notice("the suite driver listens in the data root")
    }

    /// Stops listening and removes the socket.
    package func stop() {
        SuiteDriverSocket.close(descriptor)
        try? FileManager.default.removeItem(at: socket)
    }

    /// Takes one accepted `connection`: closes it unanswered unless the kernel says its peer runs as the user
    /// `owner`, and otherwise serves it on a thread of its own for the process `pid`.
    package static func take(_ connection: Int32, owner: uid_t, pid: pid_t) {
        guard SuiteDriverSocket.peerUser(connection) == owner else {
            Log.platform.error("the suite driver closed a connection from another user unanswered")
            SuiteDriverSocket.close(connection)
            return
        }
        Thread.detachNewThread { Self.serve(connection, pid: pid) }
    }

    /// Reads one request line from `connection`, answers it on the main thread and closes the connection.
    private static func serve(_ connection: Int32, pid: pid_t) {
        let line = SuiteDriverSocket.readLine(connection, limit: requestLimit)
        let argv = ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["argv"] as? [String] ?? []
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let outcome = SuiteDriverCommands.answer(argv, pid: pid) { NSApplication.shared }
                let data = encoded(outcome.answer)
                DispatchQueue.global(qos: .userInitiated).async {
                    SuiteDriverSocket.write(data, to: connection)
                    SuiteDriverSocket.close(connection)
                }
                if let then = outcome.then {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { then() }
                    }
                }
            }
        }
    }

    /// `answer` as one JSON line.
    private static func encoded(_ answer: SuiteDriverCommands.Answer) -> Data {
        let object: [String: Any] = ["status": Int(answer.status), "out": answer.out, "err": answer.err]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"status\":4}".utf8)
        data.append(UInt8(ascii: "\n"))
        return data
    }
}
