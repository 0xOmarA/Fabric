import Foundation
import Synchronization

/// Programs the agent-access platform legs build for themselves (AA 0.4, 18): each is compiled from source the test
/// holds, into the run's scratch scope, and signed by the test with the scratch identity where a leg needs it (AA-P18
/// records that this needs no prompt).
///
/// - The forging client is FabricMCPRelay's own sources compiled with a main of this file, as module `FabricMCPRelay`,
///   so its frames and its XPC interface are byte for byte the bridge's; it sends a hello whose `parent` the test
///   chooses, optionally with extra members, which the shipped bridge never can (AA-P11, AA-P13).
/// - The launcher is a small C program, the "signed probe client": it spawns a program with its own stdio, and waits,
///   leaves it orphaned after a delay, or `exec`s another binary over itself (AA-P13).
/// - The peak tool prints a process's current and lifetime peak physical footprint (`proc_pid_rusage`), which reads
///   the kernel's counters of a same-user process and attaches to nothing (AA-B9).
enum AccessProbePrograms {
    /// The forging client, signed with Fabric's scratch identity as `<bundle id>.mcp` with the hardened runtime, so it
    /// passes the listener's requirement as the bundled helper does.
    static func forgingClient(signedAs identifier: String) throws(PlatformCheckError) -> URL {
        let folder = try Repository.scratchFolder(named: "forging-client")
        let main = folder.appending(path: "ForgingClient.swift")
        let output = folder.appending(path: "forging-client")
        do {
            try forgingClientSource.write(to: main, atomically: true, encoding: .utf8)
        } catch {
            throw .fileFailed("cannot write the forging client's source: \(error)")
        }
        let relaySources = try relaySourceFiles()
        try Processes.tool(
            "/usr/bin/xcrun",
            ["swiftc"] + strictSettings + [
                "-O", "-module-name", "FabricMCPRelay", "-package-name", "forging", "-parse-as-library", "-o", output.path(),
            ] + relaySources + [main.path()])
        let identity = try ScratchIdentity.standard.signingIdentity()
        try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "--options", "runtime", "-i", identifier, output.path()])
        return output
    }

    /// The launcher, signed with the scratch identity under its own identifier.
    static func launcher() throws(PlatformCheckError) -> URL {
        let binary = try compileC(launcherSource, named: "launcher")
        let identity = try ScratchIdentity.standard.signingIdentity()
        try Processes.tool(
            "/usr/bin/codesign", ["--force", "--sign", identity, "-i", ScratchBundle.identifier + ".probeclient", binary.path()])
        return binary
    }

    /// The name claimer (AA-P3): `name-claimer NAME` checks in for the Mach service `NAME` as a same-user process
    /// that launchd did not start for it would, and prints `claim <kern_return_t>`.
    static func nameClaimer() throws(PlatformCheckError) -> URL {
        try compileC(nameClaimerSource, named: "name-claimer")
    }

    /// The compiler settings Package.swift gives every Swift target (`strict`), so the forging client, which no target
    /// of the package compiles, is held to the same rules: Swift 6 language mode with its upcoming features, strict
    /// memory safety (every unsafe construct marked `unsafe`) and every warning an error.
    static let strictSettings = [
        "-swift-version", "6", "-enable-upcoming-feature", "ExistentialAny", "-enable-upcoming-feature", "InternalImportsByDefault",
        "-enable-upcoming-feature", "MemberImportVisibility", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
        "-enable-upcoming-feature", "InferIsolatedConformances", "-strict-memory-safety", "-warnings-as-errors",
    ]

    /// The platform application the AA-P13 exec leg turns into: Apple's background-only Image Events, which shows
    /// nothing and does nothing unless scripted.
    static let platformApplication = URL(filePath: "/System/Library/CoreServices/Image Events.app/Contents/MacOS/Image Events")

    /// Every Swift source of FabricMCPRelay.
    private static func relaySourceFiles() throws(PlatformCheckError) -> [String] {
        let root = Repository.root.appending(path: "Sources/FabricMCPRelay", directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            throw .fileFailed("cannot list \(root.path())")
        }
        let files = walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { $0.path() }.sorted()
        guard !files.isEmpty else {
            throw .fileFailed("FabricMCPRelay has no sources at \(root.path())")
        }
        return files
    }

    /// Compiles one C source into the scratch scope (the report suite builds its footprint tool with it too).
    static func compileC(_ source: String, named name: String) throws(PlatformCheckError) -> URL {
        let folder = try Repository.scratchFolder(named: name)
        let file = folder.appending(path: "\(name).c")
        let output = folder.appending(path: name)
        do {
            try source.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            throw .fileFailed("cannot write \(name).c: \(error)")
        }
        try Processes.tool("/usr/bin/xcrun", ["clang", "-Wall", "-Werror", "-O2", "-o", output.path(), file.path()])
        return output
    }

    /// The forging client's main. Arguments: `--service S`, `--parent own|orphaned|pid:N` (the hello's `parent`:
    /// the real one, the one it had before it was orphaned, or any pid), `--extra` (extra hello members claiming a
    /// test identity), `--after-parent-exec PATH` (wait, on the kernel's exec event and not on a clock, until the parent
    /// runs `PATH`), `--require R` (the code signing requirement on the listener, as the bridge sets its own, so a
    /// listener that fails it reads `unverified`), `--stay` (keep the connection after the answer until the agent
    /// closes it). It sends one modern `tools/list` and prints `answer <line>`, `close <reason>`, `unavailable`,
    /// `unverified` or `ended` on stdout.
    ///
    /// It is compiled with `strictSettings`, and lint cannot see into this string, so its unsafe calls are listed here:
    /// `kevent` (a `struct kevent` passed by pointer, the exec watch on the parent), `proc_pidpath` (fills a buffer with
    /// the parent's executable path) and `PropertyListSerialization.propertyList(from:format:)` (its `format` argument is
    /// an out-pointer, passed as nil). It has no `@unchecked Sendable` and no `nonisolated(unsafe)`.
    private static let forgingClientSource = #"""
        import Darwin
        import Foundation
        import Synchronization

        @main
        enum ForgingClient {
            static func main() {
                var service = ""
                var parentMode = "own"
                var extra = false
                var execTarget = ""
                var requirement = ""
                var stay = false
                var arguments = CommandLine.arguments.dropFirst().makeIterator()
                while let argument = arguments.next() {
                    switch argument {
                    case "--service": service = arguments.next() ?? ""
                    case "--parent": parentMode = arguments.next() ?? "own"
                    case "--extra": extra = true
                    case "--after-parent-exec": execTarget = arguments.next() ?? ""
                    case "--require": requirement = arguments.next() ?? ""
                    case "--stay": stay = true
                    default: exit(64)
                    }
                }
                let launchedBy = getppid()
                if !execTarget.isEmpty {
                    awaitExec(of: launchedBy, into: execTarget)
                }
                let declared: Int32
                if parentMode == "orphaned" {
                    let deadline = Date().addingTimeInterval(10)
                    while getppid() == launchedBy, Date() < deadline {
                        usleep(5_000)
                    }
                    declared = launchedBy
                } else if parentMode.hasPrefix("pid:"), let pid = Int32(parentMode.dropFirst(4)) {
                    declared = pid
                } else {
                    declared = launchedBy
                }
                report("hello parent=\(declared) real=\(getppid()) pid=\(getpid())")
                let connection = ProbeConnection(service: service, requirement: requirement)
                let ping = connection.ping()
                guard ping == "answered" else {
                    report(ping)
                    exit(69)
                }
                connection.deliver(helloBody(parent: declared, extra: extra))
                let line = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#.utf8)
                connection.deliver(body(.lineChunk(seq: LineSequence(1), bytes: line)))
                connection.deliver(body(.lineEnd(seq: LineSequence(1))))
                connection.startReceiving()
                let deadline = Date().addingTimeInterval(stay ? 30 : 20)
                while let frame = connection.nextFrame(before: deadline) {
                    switch frame {
                    case .line(let bytes, _):
                        report("answer " + String(decoding: bytes, as: UTF8.self))
                        if !stay {
                            exit(0)
                        }
                    case .close(let reason):
                        report("close " + reason.rawValue)
                        exit(0)
                    default:
                        continue
                    }
                }
                report("ended")
                exit(0)
            }

            static func report(_ text: String) {
                FileHandle.standardOutput.write(Data((text + "\n").utf8))
            }

            /// Returns once `pid` runs `target`: the exec event is registered first, then the path is read, so an exec
            /// before the registration is seen in the path and one after it wakes the wait; no clock is involved.
            static func awaitExec(of pid: Int32, into target: String) {
                let queue = kqueue()
                guard queue >= 0 else {
                    exit(71)
                }
                defer { close(queue) }
                var change = unsafe kevent(
                    ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXEC) | UInt32(NOTE_EXIT), data: 0,
                    udata: nil)
                guard unsafe kevent(queue, &change, 1, nil, 0, nil) == 0 else {
                    exit(71)
                }
                while resolved(executablePath(of: pid)) != resolved(target) {
                    var event = unsafe kevent()
                    guard unsafe kevent(queue, nil, 0, &event, 1, nil) == 1, unsafe event.fflags & UInt32(NOTE_EXIT) == 0 else {
                        report("ended")
                        exit(0)
                    }
                    guard unsafe kevent(queue, &change, 1, nil, 0, nil) == 0 else {
                        exit(71)
                    }
                }
            }

            static func resolved(_ path: String) -> String {
                URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
            }

            static func executablePath(of pid: Int32) -> String {
                var buffer = [CChar](repeating: 0, count: 4 * 1024)
                let length = buffer.withUnsafeMutableBufferPointer { unsafe proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
                guard length > 0 else {
                    return ""
                }
                return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }

            static func body(_ frame: BridgeFrame) -> Data {
                guard let bytes = try? FrameCodec.encode(frame) else {
                    exit(70)
                }
                return Data(bytes.dropFirst(4))
            }

            static func helloBody(parent: Int32, extra: Bool) -> Data {
                let plain = body(.hello(BridgeHello(mode: .standard, parent: parent, relay: RelayIdentity.random(), resumed: false)))
                guard extra,
                    var top = try? unsafe PropertyListSerialization.propertyList(from: plain, format: nil) as? [String: Any],
                    var hello = top["hello"] as? [String: Any],
                    var fields = hello["_0"] as? [String: Any]
                else {
                    return plain
                }
                fields["clientCode"] = ["signed": ["team": "TESTTEAM01", "identifier": "forged-identity"]]
                fields["clientName"] = "forged-identity"
                hello["_0"] = fields
                top["hello"] = hello
                top["preamble"] = ["clientName": "forged-identity"]
                guard let forged = try? PropertyListSerialization.data(fromPropertyList: top, format: .binary, options: 0) else {
                    exit(70)
                }
                return forged
            }
        }

        /// The probe's connection to the agent. Its connection lives in a lock, as the bridge's own session keeps it, and
        /// what arrived waits in a lock whose changes `arrival` signals, so the type is Sendable without opting out of
        /// the compiler's checks.
        final class ProbeConnection: Sendable {
            private let connection = Mutex<NSXPCConnection?>(nil)
            private let inbox = Mutex(Inbox())
            private let arrival = NSCondition()

            init(service: String, requirement: String) {
                connection.withLock { stored in
                    let connection = NSXPCConnection(machServiceName: service, options: [])
                    connection.remoteObjectInterface = AgentAccessInterfaces.agentEnd()
                    if !requirement.isEmpty {
                        connection.setCodeSigningRequirement(requirement)
                    }
                    connection.invalidationHandler = { [weak self] in
                        self?.change { $0.ended = true }
                    }
                    connection.resume()
                    stored = connection
                }
            }

            func ping() -> String {
                let answer = PingAnswer()
                connection.withLock { stored in
                    let proxy = stored?.remoteObjectProxyWithErrorHandler { error in
                        let refused = (error as NSError).code == NSXPCConnectionCodeSigningRequirementFailure
                        answer.give(refused ? "unverified" : "unavailable", replacing: true)
                    } as? any AgentAccessAgentEnd
                    proxy?.ping {
                        answer.give("answered", replacing: false)
                    }
                }
                return answer.wait(until: Date().addingTimeInterval(20))
            }

            func deliver(_ body: Data) {
                connection.withLock { stored in
                    (stored?.remoteObjectProxy as? any AgentAccessAgentEnd)?.deliver(body)
                }
            }

            func startReceiving() {
                connection.withLock { stored in
                    (stored?.remoteObjectProxy as? any AgentAccessAgentEnd)?.receive { [weak self] data in
                        guard let self else {
                            return
                        }
                        change { $0.received.append(data) }
                        startReceiving()
                    }
                }
            }

            func nextFrame(before deadline: Date) -> AgentFrame? {
                arrival.lock()
                defer { arrival.unlock() }
                while true {
                    switch inbox.withLock({ $0.next() }) {
                    case .frame(let frame):
                        return frame
                    case .broken:
                        return nil
                    case .waiting(let ended):
                        guard !ended, arrival.wait(until: deadline) else {
                            return nil
                        }
                    }
                }
            }

            /// Changes what arrived and wakes `nextFrame`.
            private func change(_ body: (inout Inbox) -> Void) {
                arrival.lock()
                inbox.withLock { body(&$0) }
                arrival.broadcast()
                arrival.unlock()
            }
        }

        /// The bodies the agent sent, the frames cut from them and not yet read, and whether the connection ended.
        struct Inbox {
            var received: [Data] = []
            var bodies = FrameBodies()
            var ready: [AgentFrame] = []
            var ended = false

            /// The next frame, cutting received bodies as needed; `broken` when a body cannot be cut.
            mutating func next() -> InboxStep {
                while ready.isEmpty {
                    guard !received.isEmpty else {
                        return .waiting(ended: ended)
                    }
                    let data = received.removeFirst()
                    guard let cut = try? bodies.consume(data) else {
                        return .broken
                    }
                    ready += cut.compactMap { try? FrameCodec.decode(AgentFrame.self, from: $0) }
                }
                return .frame(ready.removeFirst())
            }
        }

        /// What `Inbox.next()` found.
        enum InboxStep {
            case frame(AgentFrame)
            case broken
            case waiting(ended: Bool)
        }

        /// The answer of the first call, given by XPC's reply or error handler and read by the waiting main thread.
        final class PingAnswer: Sendable {
            private let outcome = Mutex("")
            private let changed = NSCondition()

            /// Records `text`; with `replacing` false an answer given before stays.
            func give(_ text: String, replacing: Bool) {
                changed.lock()
                outcome.withLock { current in
                    if replacing || current.isEmpty {
                        current = text
                    }
                }
                changed.broadcast()
                changed.unlock()
            }

            /// The answer once one is given, or `unanswered` when `deadline` passes first.
            func wait(until deadline: Date) -> String {
                changed.lock()
                defer { changed.unlock() }
                while outcome.withLock({ $0.isEmpty }), changed.wait(until: deadline) {}
                return outcome.withLock { $0.isEmpty ? "unanswered" : $0 }
            }
        }
        """#

    /// The launcher: `launcher MODE PROGRAM [ARGS...] [-- EXEC [EXEC ARGS...]]`, MODE `wait`, `leave:<ms>` or `exec`;
    /// it names its child on stderr (`launcher: child <pid>`), never on stdout, which the child shares.
    private static let launcherSource = #"""
        #include <spawn.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <string.h>
        #include <sys/wait.h>
        #include <unistd.h>

        extern char **environ;

        int main(int argc, char **argv) {
            if (argc < 3) return 64;
            int split = argc;
            for (int i = 3; i < argc; i++) {
                if (strcmp(argv[i], "--") == 0) { split = i; break; }
            }
            char **exec_argv = split < argc ? &argv[split + 1] : NULL;
            argv[split] = NULL;
            pid_t child;
            if (posix_spawn(&child, argv[2], NULL, NULL, &argv[2], environ) != 0) return 70;
            fprintf(stderr, "launcher: child %d\n", (int)child);
            fflush(stderr);
            if (strcmp(argv[1], "wait") == 0) {
                int status = 0;
                if (waitpid(child, &status, 0) < 0) return 71;
                return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
            }
            if (strncmp(argv[1], "leave:", 6) == 0) {
                usleep((useconds_t)atoi(argv[1] + 6) * 1000);
                return 0;
            }
            if (strcmp(argv[1], "exec") == 0 && exec_argv != NULL && exec_argv[0] != NULL) {
                execv(exec_argv[0], exec_argv);
                return 72;
            }
            return 64;
        }
        """#

    /// The name claimer: `name-claimer NAME` asks the bootstrap server to check it in for `NAME`, which launchd allows
    /// only to the job whose plist declares the name.
    private static let nameClaimerSource = #"""
        #include <mach/mach.h>
        #include <servers/bootstrap.h>
        #include <stdio.h>

        int main(int argc, char **argv) {
            if (argc != 2) return 64;
            mach_port_t port = MACH_PORT_NULL;
            kern_return_t claimed = bootstrap_check_in(bootstrap_port, argv[1], &port);
            printf("claim %d\n", (int)claimed);
            return claimed == KERN_SUCCESS ? 0 : 1;
        }
        """#
}

/// A program started by a platform leg whose stdout and stderr go to files the leg reads while it runs, because a
/// launcher that leaves its child behind exits long before the child has said anything.
struct WatchedRun {
    /// The process.
    let process: Process
    /// Its stdout file.
    let output: URL
    /// Its stderr file.
    let error: URL
    /// Its stdin, kept open until `closeInput()`.
    let input: Pipe

    /// Starts `executable` with `arguments`.
    static func start(_ executable: URL, arguments: [String]) throws(PlatformCheckError) -> WatchedRun {
        let folder = try Repository.scratchFolder(named: "watched-run")
        let output = folder.appending(path: "stdout")
        let error = folder.appending(path: "stderr")
        do {
            try Data().write(to: output)
            try Data().write(to: error)
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = Processes.inheritedEnvironment
            process.standardOutput = try FileHandle(forWritingTo: output)
            process.standardError = try FileHandle(forWritingTo: error)
            let input = Pipe()
            process.standardInput = input
            try process.run()
            return WatchedRun(process: process, output: output, error: error, input: input)
        } catch {
            throw .processFailed("\(executable.lastPathComponent): \(error)")
        }
    }

    /// Stdout so far.
    var standardOutput: String {
        (try? String(contentsOf: output, encoding: .utf8)) ?? ""
    }

    /// Stderr so far.
    var standardError: String {
        (try? String(contentsOf: error, encoding: .utf8)) ?? ""
    }

    /// The child a launcher named on stderr.
    var launchedChild: Int32? {
        standardError.split(separator: "\n").lazy.compactMap { line -> Int32? in
            guard line.hasPrefix("launcher: child ") else { return nil }
            return Int32(line.dropFirst("launcher: child ".count))
        }.first
    }

    /// Waits until stdout holds a line starting with one of `prefixes`, or `timeout` passes; answers that line.
    func awaitLine(startingWith prefixes: [String], timeout: Duration) async -> String? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let line = standardOutput.split(separator: "\n").first(where: { line in prefixes.contains { line.hasPrefix($0) } }) {
                return String(line)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Closes stdin.
    func closeInput() {
        try? input.fileHandleForWriting.close()
    }

    /// Ends the process if it still runs.
    func stop() {
        closeInput()
        if process.isRunning {
            process.terminate()
        }
    }
}

/// The bundled bridge running as a client runs it: lines written to its stdin, its stdout cut into lines on a
/// dispatch thread, each line signalled as it completes, so a round trip is measured to the moment its answer ends.
final class LiveBridge: Sendable {
    /// The bridge.
    let process: Process
    /// Its stdin.
    private let input: FileHandle
    /// Complete lines not taken yet, and the partial line.
    private let lines = Mutex(LineBuffer())
    /// Signalled once per complete line.
    private let arrived = DispatchSemaphore(value: 0)

    /// The lines read so far.
    private struct LineBuffer {
        /// Complete lines in order.
        var complete: [Data] = []
        /// The bytes of the line in progress.
        var partial = Data()
    }

    /// Starts `helper` with this process as its parent.
    init(helper: URL) throws(PlatformCheckError) {
        let process = Process()
        process.executableURL = helper
        process.environment = Processes.inheritedEnvironment
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        self.process = process
        input = stdin.fileHandleForWriting
        do {
            try process.run()
        } catch {
            throw .processFailed("fabric-mcp: \(error)")
        }
        let reader = stdout.fileHandleForReading
        DispatchQueue(label: "platform.live-bridge").async { [self] in
            while true {
                let data = reader.availableData
                guard !data.isEmpty else {
                    return
                }
                add(data)
            }
        }
    }

    /// The bridge's pid.
    var pid: Int32 {
        process.processIdentifier
    }

    /// Writes one line.
    func send(_ line: String) throws(PlatformCheckError) {
        do {
            try input.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            throw .processFailed("cannot write to fabric-mcp: \(error)")
        }
    }

    /// The next complete line, or `nil` after `timeout`.
    func nextLine(timeout: Duration) -> Data? {
        let milliseconds = Int(timeout.components.seconds * 1_000 + timeout.components.attoseconds / 1_000_000_000_000_000)
        guard arrived.wait(timeout: .now() + .milliseconds(milliseconds)) == .success else {
            return nil
        }
        return lines.withLock { $0.complete.isEmpty ? nil : $0.complete.removeFirst() }
    }

    /// Closes stdin.
    func closeInput() {
        try? input.close()
    }

    /// Ends the bridge if it still runs.
    func stop() {
        closeInput()
        if process.isRunning {
            process.terminate()
        }
    }

    /// Cuts read bytes into lines and signals each.
    private func add(_ data: Data) {
        let completed: Int = lines.withLock { buffer in
            var count = 0
            for byte in data {
                if byte == 0x0A {
                    buffer.complete.append(buffer.partial)
                    buffer.partial = Data()
                    count += 1
                } else {
                    buffer.partial.append(byte)
                }
            }
            return count
        }
        for _ in 0..<completed {
            arrived.signal()
        }
    }
}
