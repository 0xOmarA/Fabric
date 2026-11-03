internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import Foundation
internal import os

/// The app host's `HolderProbe` (backbone 3.3, PN 1.3.3, PN-S34): what the production `RunningProcessProbe` confirms
/// through `NSRunningApplication` for the bundle, confirmed here from the process table, since a host is a plain
/// executable that LaunchServices does not resolve. Every host records its lock holder role as `host`, which the
/// coordinator leaves to this probe.
///
/// | Process `pid` | Answer |
/// |---|---|
/// | gone (`kill(pid, 0)` fails with `ESRCH`, or no row in the process table) | `notRunning` |
/// | stopped (`SIGSTOP`, state `T`) | `unconfirmed`: never signalled, so escalation sends `SIGTERM` only to a running holder (PN-S34 "never while stopped") and no timeout takes ownership from a live holder (C11) |
/// | another executable than this host's, symlinks resolved | `unconfirmed` |
/// | this host's executable started with `--host-role=agent` | `headlessRole` |
/// | this host's executable in another role | `uiRole` |
///
/// The table is read with `/bin/ps -o stat= -o comm=` and `-o args=` for the pid, which only list the process (they
/// never attach to it). The agent host keeps `NoHolderProbe`: the agent never escalates.
///
/// Every answer is also written as the event `holderProbe` (PN 4.4): the escalation asks only once its threshold of
/// awake time passed, so a test that must show the app still waiting after that moment (a stopped holder, PN-S34)
/// waits for the probe's answer instead of a fixed time.
///
/// ```swift
/// let probe = HostHolderProbe(output: output)
/// if case .headlessRole = await probe.identify(pid: holder) { await probe.terminate(pid: holder) }
/// ```
///
/// ```
/// ← {"event": "holderProbe", "data": {"pid": 4242, "answer": "unconfirmed", "at": 812}}
/// ```
struct HostHolderProbe: HolderProbe {
    /// This host's executable, symlinks resolved.
    private let executable: URL
    /// Where the answers go as events.
    private let output: HostOutput

    /// A probe for the executable this process was started from, reporting to `output`.
    init(output: HostOutput) {
        let started = Bundle.main.executableURL ?? URL(filePath: ProcessInfo.processInfo.arguments.first ?? ProcessInfo.processInfo.processName)
        executable = started.resolvingSymlinksInPath()
        self.output = output
    }

    /// What process `pid` is, reported as an event.
    func identify(pid: Int32) async -> ProbedProcess {
        let answer = await answer(for: pid)
        output.event(
            "holderProbe",
            JSONObject(members: [
                JSONObject.Member(key: "pid", value: .number(JSONNumber(Int64(pid)))),
                JSONObject.Member(key: "answer", value: .string(Self.name(of: answer))),
            ]))
        return answer
    }

    /// What the process table says process `pid` is.
    private func answer(for pid: Int32) async -> ProbedProcess {
        if kill(pid, 0) != 0, errno == ESRCH {
            return .notRunning
        }
        guard let row = await ProcessTableRow.read(pid: pid) else {
            return .notRunning
        }
        guard !row.isStopped, URL(filePath: row.command).resolvingSymlinksInPath() == executable else {
            return .unconfirmed
        }
        return row.isAgentHost ? .headlessRole : .uiRole
    }

    /// The event's name of an answer.
    private static func name(of answer: ProbedProcess) -> String {
        switch answer {
        case .headlessRole: "headlessRole"
        case .uiRole: "uiRole"
        case .unconfirmed: "unconfirmed"
        case .notRunning: "notRunning"
        }
    }

    /// Sends `SIGTERM` to `pid`; the caller confirmed it is an agent host.
    func terminate(pid: Int32) async {
        guard kill(pid, SIGTERM) == 0 else {
            Log.ownership.error("SIGTERM to the agent host failed: errno \(errno, privacy: .public)")
            return
        }
        Log.ownership.notice("sent SIGTERM to the agent host, pid \(pid, privacy: .public)")
    }
}

/// One process's row of the process table: its state, its executable and its arguments.
private struct ProcessTableRow: Sendable {
    /// `ps`'s state letters (`R`, `S`, `T`, …).
    let state: String
    /// The executable path.
    let command: String
    /// The command line, split at spaces.
    let arguments: [String]

    /// Whether the process is stopped.
    var isStopped: Bool {
        state.hasPrefix("T")
    }

    /// Whether the command line names the agent role, in either spelling `HostOptions` accepts.
    var isAgentHost: Bool {
        arguments.contains("--host-role=agent") || zip(arguments, arguments.dropFirst()).contains { $0 == "--host-role" && $1 == "agent" }
    }

    /// The row of `pid`, `nil` when the table has none or `ps` could not run.
    static func read(pid: Int32) async -> ProcessTableRow? {
        guard let head = await column(["-o", "stat=", "-o", "comm="], pid: pid), let space = head.firstIndex(of: " "),
            let arguments = await column(["-o", "args="], pid: pid)
        else {
            return nil
        }
        return ProcessTableRow(
            state: String(head[..<space]), command: String(head[space...]).trimmingCharacters(in: .whitespaces),
            arguments: arguments.split(separator: " ").map(String.init))
    }

    /// The trimmed output of `ps` with `options` for `pid`, `nil` when it found no row or could not run. The process's
    /// end is an external wait (backbone 3.7) that its termination handler ends; its one line of output stays in the
    /// pipe until then.
    private static func column(_ options: [String], pid: Int32) async -> String? {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = options + ["-p", String(pid)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let started = await ExternalWait.wait(on: "host.processTable") { (resumer: TrackedResumer<Bool, Never>) in
            process.terminationHandler = { _ in _ = resumer.resume(returning: true) }
            do {
                try process.run()
            } catch {
                _ = resumer.resume(returning: false)
            }
        }
        guard started else {
            return nil
        }
        let output = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        let line = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !line.isEmpty else {
            return nil
        }
        return line
    }
}
