import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The `store.transaction` signpost intervals of Fabric processes (backbone 7.5: every fenced write is one), streamed
/// by `/usr/bin/log stream --signpost` for as long as the capture runs. A weaker oracle for "every transaction is
/// under 200 ms": the interval is Fabric's own measurement, taken around `BEGIN` to `COMMIT`.
final class SignpostCapture: Sendable {
    /// The `log stream` process.
    private let process: ManagedProcess

    /// Starts streaming the signposts of every `FabricHost` process, logging into `folder`.
    static func start(folder: URL) async throws -> SignpostCapture {
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "signposts", executable: URL(filePath: "/usr/bin/log"),
                arguments: [
                    "stream", "--signpost", "--style", "ndjson", "--predicate",
                    "process == \"FabricHost\" AND subsystem == \"\(BuildIdentity.bundleIdentifier)\"",
                ],
                logFile: folder.appending(path: "signposts.log", directoryHint: .notDirectory), input: .lifeline, output: .lines))
        try await eventually("log stream starts", timeout: .seconds(30)) {
            !process.output.lines.isEmpty
        }
        return SignpostCapture(process: process)
    }

    /// A capture over a started process.
    private init(process: ManagedProcess) {
        self.process = process
    }

    /// The durations of the completed intervals named `name` of process `pid` so far.
    func intervals(named name: String, of pid: Int32) -> [Duration] {
        var begins: [String: Double] = [:]
        var durations: [Duration] = []
        for line in process.output.lines {
            guard let document = try? JSONDocument.parse(Array(line.utf8)), let record = Optional(document.root),
                (try? record.decode(String.self, at: "signpostName")) == name, (try? record.decode(Int64.self, at: "processID")) == Int64(pid),
                let type = try? record.decode(String.self, at: "signpostType"), let identifier = record[JSONKey("signpostID")].map({ String(describing: $0.raw) }),
                let seconds = Self.seconds(of: record)
            else {
                continue
            }
            switch type {
            case "begin": begins[identifier] = seconds
            case "end":
                if let begin = begins.removeValue(forKey: identifier) {
                    durations.append(.milliseconds(Int64((seconds - begin) * 1_000)))
                }
            default: break
            }
        }
        return durations
    }

    /// Ends the stream.
    func stop() async {
        process.closeInput()
        _ = await process.waitForExit(timeout: .seconds(10))
    }

    /// The record's time in seconds since the epoch, from its `timestamp` text (`yyyy-MM-dd HH:mm:ss.SSSSSS±zzzz`).
    private static func seconds(of record: JSONView) -> Double? {
        guard let text = try? record.decode(String.self, at: "timestamp") else {
            return nil
        }
        let parts = text.split(separator: " ")
        guard parts.count >= 2 else {
            return nil
        }
        let clock = parts[1].split(separator: ":")
        guard clock.count == 3, let hours = Double(clock[0]), let minutes = Double(clock[1]),
            let secondsText = clock[2].split(whereSeparator: { $0 == "+" || $0 == "-" }).first, let seconds = Double(secondsText)
        else {
            return nil
        }
        return hours * 3_600 + minutes * 60 + seconds
    }
}

/// Samples a process's physical footprint with `/usr/bin/footprint` (the measure backbone 9.1's footprint budgets
/// name) until stopped, keeping the largest sample.
actor FootprintSampler {
    /// The largest footprint seen, in bytes.
    private(set) var peak: Int64 = 0
    /// How many samples were taken.
    private(set) var samples = 0

    /// A sampler with no samples.
    init() {}

    /// Samples `pid` every `interval` until `running` stops.
    func sample(_ pid: Int32, every interval: Duration, while running: RunFlag) async throws {
        while await running.isRunning {
            if let bytes = Self.footprint(of: pid) {
                peak = max(peak, bytes)
                samples += 1
            }
            try await Task.sleep(for: interval)
        }
    }

    /// The physical footprint of `pid` now, `nil` when the tool cannot read it (the process is gone).
    private static func footprint(of pid: Int32) -> Int64? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(pid), "-f", "bytes", "--noCategories"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "Footprint: ") else {
            return nil
        }
        return Int64(text[range.upperBound...].prefix { $0.isNumber })
    }
}
