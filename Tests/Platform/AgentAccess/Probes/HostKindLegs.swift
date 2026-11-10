import Foundation
import Testing

extension PlatformChecks.AgentAccessProbes {
    /// AA-P7's Terminal leg: a program run from a shell Terminal starts under `/usr/bin/login` measures as Terminal, a
    /// `.terminal` host, past `login` and the shells. Terminal opens a new window for the leg's script, which becomes its
    /// key window and takes the keystrokes when Terminal is the app the person is typing in (`open -g` keeps only an app
    /// that is not active from activating), so the leg is skipped whenever the run asks for the built-in display, with one
    /// display or more (`.takesFocus`); like every leg it registers the job (`.registersABackgroundItem`). The leg's own
    /// record `skipped(takesFocus)` (`HostLeg.runInANewWindow`) is the backstop.
    @Test(.registersABackgroundItem, .takesFocus) func terminalLegNamesTerminal() async throws {
        // Arrange
        let leg = HostLeg.terminal

        // Act
        let outcome = try await leg.runInANewWindow(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's iTerm2 leg: as Terminal's, for iTerm2; recorded `skipped(hostAbsent)` when iTerm2 is not installed, and
    /// skipped as Terminal's whenever the run asks for the built-in display.
    @Test(.registersABackgroundItem, .takesFocus) func iTermLegNamesITerm() async throws {
        // Arrange
        let leg = HostLeg.iTerm2

        // Act
        let outcome = try await leg.runInANewWindow(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's `ssh` leg: a program run over `ssh` into this Mac measures as the SSH session (`sshd-session`), a
    /// `.remoteSession` host; recorded `skipped(remoteLoginUnavailable)` when a key login to this Mac does not succeed
    /// without a prompt (Remote Login off, or no key the Mac accepts from a file; no agent is asked, `HostLeg.sshOptions`).
    @Test(.registersABackgroundItem) func sshLegNamesTheRemoteSession() async throws {
        // Arrange
        let leg = HostLeg.ssh

        // Act
        let outcome = try await leg.run(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's tmux leg: a program run inside tmux, whose server's parent is launchd, measures as tmux, a `.terminal`
    /// host; recorded `skipped(hostAbsent)` when tmux is not installed.
    @Test(.registersABackgroundItem) func tmuxLegNamesTmux() async throws {
        // Arrange
        let leg = HostLeg.tmux

        // Act
        let outcome = try await leg.run(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's screen leg: as tmux's, for screen.
    @Test(.registersABackgroundItem) func screenLegNamesScreen() async throws {
        // Arrange
        let leg = HostLeg.screen

        // Act
        let outcome = try await leg.run(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's `sudo` leg: `sudo` is never stepped over, so a program run under it measures as `sudo` itself; recorded
    /// `skipped(sudoNeedsPassword)` when `sudo -n` would need a password, which the suite never types.
    @Test(.registersABackgroundItem) func sudoLegIsNotSteppedOver() async throws {
        // Arrange
        let leg = HostLeg.sudo

        // Act
        let outcome = try await leg.run(listening: Self.listening)

        // Assert
        leg.expectDocumentedAnswer(outcome)
    }

    /// AA-P7's fuse leg: the probe reads the installed desktop client's Electron framework with `ElectronFuses`, which
    /// needs no session of the client; recorded `skipped(clientAbsent)` only when the client is not installed.
    @Test(.registersABackgroundItem) func desktopClientFusesAreRead() async throws {
        // Arrange
        let facts = try FactRecord("AA-P7-fuses")
        let framework = HostLeg.desktopClientFramework
        guard FileManager.default.fileExists(atPath: framework.path(percentEncoded: false)) else {
            try facts.note("outcome", "skipped(clientAbsent)")
            try facts.finish()
            return
        }
        let listening = try await Self.listening()
        defer { listening.bundle.tearDown() }

        // Act
        let read = try await listening.bundle.perform("readElectronFuses", on: .agent, argument: framework.path(percentEncoded: false))
        try facts.note("outcome", "read")
        try facts.note("read", read.values)
        try facts.finish()

        // Assert
        #expect(read.values["exists"] == "true")
        #expect(["closed", "runnableAsNode"].contains(read.values["fuses"] ?? ""))
    }
}

/// One host of AA-P7: how the leg starts the bundled bridge under it, when it can, and what the measurement must name.
enum HostLeg: String, CaseIterable {
    /// Terminal, through a `.command` file Launch Services opens in a new window of it (no Automation permission needed);
    /// run through `runInANewWindow(listening:)`.
    case terminal
    /// iTerm2, the same way.
    case iTerm2
    /// An `ssh` key login into this Mac.
    case ssh
    /// A detached tmux session on a socket of its own.
    case tmux
    /// A detached screen session.
    case screen
    /// `sudo -n`.
    case sudo

    /// The desktop client's Electron framework binary, read by the fuse leg.
    static let desktopClientFramework = URL(
        filePath: "/Applications/Claude.app/Contents/Frameworks/Electron Framework.framework/Electron Framework")

    /// The modern `tools/list` line every leg sends.
    private static let toolsList =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#

    /// What a measurement under this host must say: its host kind and a part of its signing identifier.
    private var expected: ExpectedMeasurement {
        switch self {
        case .terminal: ExpectedMeasurement(kind: "terminal", code: "com.apple.Terminal")
        case .iTerm2: ExpectedMeasurement(kind: "terminal", code: "com.googlecode.iterm2")
        case .ssh: ExpectedMeasurement(kind: "remoteSession", code: "com.apple.sshd")
        case .tmux: ExpectedMeasurement(kind: "terminal", code: "tmux")
        case .screen: ExpectedMeasurement(kind: "terminal", code: "com.apple.screen")
        case .sudo: ExpectedMeasurement(kind: "interpreter", code: "com.apple.sudo")
        }
    }

    /// The tmux binary, wherever a package manager put it.
    private static var tmuxPath: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Why this leg cannot run here, or `nil` when it can; never asks for a password or shows a prompt.
    private func unavailable(scratch: URL) -> String? {
        switch self {
        case .terminal:
            FileManager.default.fileExists(atPath: "/System/Applications/Utilities/Terminal.app") ? nil : "skipped(hostAbsent)"
        case .iTerm2:
            FileManager.default.fileExists(atPath: "/Applications/iTerm.app") ? nil : "skipped(hostAbsent)"
        case .ssh:
            (try? Processes.run(URL(filePath: "/usr/bin/ssh"), arguments: Self.sshOptions(scratch: scratch) + ["localhost", "true"]))?
                .status == 0 ? nil : "skipped(remoteLoginUnavailable)"
        case .tmux:
            Self.tmuxPath == nil ? "skipped(hostAbsent)" : nil
        case .screen:
            FileManager.default.isExecutableFile(atPath: "/usr/bin/screen") ? nil : "skipped(hostAbsent)"
        case .sudo:
            (try? Processes.run(URL(filePath: "/usr/bin/sudo"), arguments: ["-n", "true"]))?.status == 0 ? nil : "skipped(sudoNeedsPassword)"
        }
    }

    /// The app that opens a new window for this leg's script: Terminal or iTerm2; nil for the tmux, screen, `ssh` and
    /// `sudo` legs, which open no window.
    private var windowApp: String? {
        switch self {
        case .terminal: "Terminal"
        case .iTerm2: "iTerm"
        case .ssh, .tmux, .screen, .sudo: nil
        }
    }

    /// `ssh` options that never prompt, never ask an agent and never touch the user's own `known_hosts`: `BatchMode`
    /// stops ssh's own prompts, and `IdentityAgent=none` keeps it from the user's agent, which may ask for its approval in
    /// a window of its own (1Password's SSH agent does), so the login uses only key files that need no passphrase.
    private static func sshOptions(scratch: URL) -> [String] {
        [
            "-o", "BatchMode=yes", "-o", "IdentityAgent=none", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=\(scratch.appending(path: "known_hosts").path(percentEncoded: false))",
        ]
    }

    /// Starts `script` under this host without waiting for it; a host that opens a window runs only through
    /// `runInANewWindow(listening:)`.
    private func start(_ script: URL, scratch: URL) throws {
        let path = script.path(percentEncoded: false)
        switch self {
        case .terminal, .iTerm2:
            throw PlatformCheckError.processFailed("the \(rawValue) leg opens a window, so it runs only in a new window of its app")
        case .ssh:
            try Self.detached("/usr/bin/ssh", Self.sshOptions(scratch: scratch) + ["localhost", "/bin/sh", path])
        case .tmux:
            guard let tmux = Self.tmuxPath else {
                throw PlatformCheckError.processFailed("tmux is not installed")
            }
            try Processes.tool(tmux, ["-L", Self.sessionName, "new-session", "-d", "-s", Self.sessionName, "/bin/sh " + path])
        case .screen:
            try Processes.tool("/usr/bin/screen", ["-dmS", Self.sessionName, "/bin/sh", path])
        case .sudo:
            try Self.detached("/usr/bin/sudo", ["-n", "/bin/sh", path])
        }
    }

    /// Ends what `start` left running: the tmux server and the screen session (each ends with its script too).
    private func stop() {
        switch self {
        case .tmux:
            if let tmux = Self.tmuxPath {
                _ = try? Processes.run(URL(filePath: tmux), arguments: ["-L", Self.sessionName, "kill-server"])
            }
        case .screen:
            _ = try? Processes.run(URL(filePath: "/usr/bin/screen"), arguments: ["-S", Self.sessionName, "-X", "quit"])
        case .terminal, .iTerm2, .ssh, .sudo:
            break
        }
    }

    /// The tmux socket and screen session name the legs use, so they never touch the user's own sessions.
    private static let sessionName = "fabric-aa-p7"

    /// Runs a program in the background; the leg waits for its script's status file, not for the program.
    private static func detached(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Runs a leg whose host opens no window (tmux, screen, `ssh`, `sudo`) and records `AA-P7-<leg>`, as
    /// `measure(listening:refusal:start:)` describes.
    func run(listening: () async throws -> PlatformChecks.AgentAccessProbes.Listening) async throws -> LegOutcome {
        try await measure(listening: listening, refusal: nil) { script, scratch in try start(script, scratch: scratch) }
    }

    /// Runs the Terminal or iTerm2 leg and records `AA-P7-<leg>`: Launch Services opens the leg's script in a new
    /// window of the app (`open -g -a`). That window becomes the app's key window, and when the app is the one the person
    /// is typing in it takes the keystrokes (`-g` keeps only an app that is not active from activating); it shows where
    /// the app chooses, and it stays after the script ends. So the leg is recorded `skipped(takesFocus)` whenever the run
    /// asks for the built-in display, with one display or more (`UnplacedWindows.focusIsRuledOut`), before anything
    /// starts. Its checks carry `.takesFocus`, which skips them first; this record is the backstop.
    func runInANewWindow(listening: () async throws -> PlatformChecks.AgentAccessProbes.Listening) async throws -> LegOutcome {
        guard let app = windowApp else {
            throw PlatformCheckError.processFailed("the \(rawValue) leg opens no window, so it never runs in a new window")
        }
        let refusal = UnplacedWindows.focusIsRuledOut ? UnplacedWindows.focusSkipReason : nil
        return try await measure(listening: listening, refusal: refusal) { script, _ in
            try Processes.tool("/usr/bin/open", ["-g", "-a", app, script.path(percentEncoded: false)])
        }
    }

    /// Runs the leg and records `AA-P7-<leg>`: when the host can run unattended and `refusal` is nil, a scratch bundle
    /// from `listening` serves the probe listener, the bridge, started by a script under the host (`start`), sends one
    /// `tools/list` line from a file with its input held open until its answer is written to a file, and the listener's
    /// newest measurement is the leg's answer; otherwise the leg is recorded skipped with its reason (the host's
    /// absence first, then `refusal`) and no bundle is started.
    private func measure(
        listening: () async throws -> PlatformChecks.AgentAccessProbes.Listening, refusal: String?, start: (URL, URL) throws -> Void
    ) async throws -> LegOutcome {
        let facts = try FactRecord("AA-P7-\(rawValue)")
        let scratch = try Repository.scratchFolder(named: "aa-p7-\(rawValue)")
        if let reason = unavailable(scratch: scratch) ?? refusal {
            try facts.note("outcome", reason)
            try facts.finish()
            return .skipped(reason)
        }
        let bundle = try await listening().bundle
        defer { bundle.tearDown() }
        let files = LegFiles(folder: scratch)
        try Data((Self.toolsList + "\n").utf8).write(to: files.input)
        let script = scratch.appending(path: "leg.command")
        try files.script(helper: bundle.helper).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
        let before = try bundle.records().filter { $0.token == "access-connection" }.count
        try start(script, scratch)
        defer { stop() }
        let status = try await files.awaitStatus(timeout: .seconds(45))
        let measured = try bundle.records().filter { $0.token == "access-connection" }.dropFirst(before).map(\.values)
        let answer = (try? String(contentsOf: files.output, encoding: .utf8)) ?? ""
        try facts.note("outcome", "ran")
        try facts.note("bridgeStatus", status)
        try facts.note("answer", answer)
        try facts.note("measurements", measured)
        try facts.finish()
        return .ran(answer: answer, measurements: measured)
    }

    /// The pass column of AA-P7 for this host: a skipped leg is one of the designed branches; a leg that ran answered
    /// `tools/list` and measured its client once, as the host's kind and code, within three wrapper steps.
    func expectDocumentedAnswer(_ outcome: LegOutcome) {
        guard case .ran(let answer, let measured) = outcome else {
            return
        }
        #expect(answer.contains(#""tools""#))
        #expect(measured.count == 1)
        #expect(measured.last?["outcome"] == "measured")
        #expect(measured.last?["kind"] == expected.kind)
        #expect(measured.last?["code"]?.contains(expected.code) == true)
        #expect(Int(measured.last?["steps"] ?? "") ?? 4 <= 3)
    }
}

/// What one AA-P7 host leg did.
enum LegOutcome {
    /// The host could not run unattended, for this recorded reason.
    case skipped(String)
    /// The bridge ran under the host: its answer and the listener's measurements of the leg's connections.
    case ran(answer: String, measurements: [[String: String]])
}

/// What a leg's measurement must name.
private struct ExpectedMeasurement {
    /// The host kind's raw value.
    let kind: String
    /// A part of the measured signing identifier.
    let code: String
}

/// The files one leg's script reads and writes.
private struct LegFiles {
    /// The leg's scratch folder.
    let folder: URL

    /// The line the bridge reads.
    var input: URL { folder.appending(path: "in.jsonl") }
    /// The bridge's standard output.
    var output: URL { folder.appending(path: "out.jsonl") }
    /// The bridge's standard error.
    var error: URL { folder.appending(path: "err.txt") }
    /// The bridge's exit status, written last and moved into place whole.
    var status: URL { folder.appending(path: "status") }

    /// The bridge's standard input, a FIFO the script's writer holds open until the answer is written.
    var inputPipe: URL { folder.appending(path: "in.fifo") }
    /// The bridge's standard output, a FIFO the script's reader drains.
    var outputPipe: URL { folder.appending(path: "out.fifo") }
    /// The FIFO on which the reader tells the writer that the answer line is written.
    var answered: URL { folder.appending(path: "answered.fifo") }

    /// The script: runs the bridge as a child of the host's shell (never `exec`, so the walk sees the shell and
    /// steps over it as it would for a user's command), then writes its status. The bridge exits soon after its
    /// standard input ends (by design), so its input stays open until its answer is written, event-driven: a
    /// background writer sends the line and then blocks on `answered.fifo`, a background reader writes the first line
    /// of the bridge's output to `out.jsonl`, opens `answered.fifo` (which ends the writer, and with it the bridge's
    /// input) and drains the rest. A bridge that exits without answering ends the reader's read the same way, so no
    /// branch waits on a clock.
    func script(helper: URL) -> String {
        let quote = { (url: URL) in "'" + url.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
            #!/bin/sh
            rm -f \(quote(inputPipe)) \(quote(outputPipe)) \(quote(answered))
            mkfifo \(quote(inputPipe)) \(quote(outputPipe)) \(quote(answered))
            ( cat \(quote(input)); read -r _ < \(quote(answered)) ) > \(quote(inputPipe)) &
            ( IFS= read -r line; printf '%s\\n' "$line" > \(quote(output)); echo answered > \(quote(answered)); cat > /dev/null ) < \(quote(outputPipe)) &
            \(quote(helper)) < \(quote(inputPipe)) > \(quote(outputPipe)) 2> \(quote(error))
            echo $? > \(quote(status)).partial
            wait
            mv \(quote(status)).partial \(quote(status))
            """
    }

    /// The bridge's exit status once the script has written it, or `timedOut`.
    func awaitStatus(timeout: Duration) async throws(PlatformCheckError) -> String {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: status, encoding: .utf8) {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        throw .timedOut("the bridge's status under the host")
    }
}
