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

/// A host's physical-footprint high-water mark (the kernel's largest `phys_footprint` of the process since it started,
/// the measure backbone 9.1's footprint budgets name), as the host reads it itself: its `footprint` line answers
/// `ri_lifetime_max_phys_footprint` from `proc_pid_rusage` on its own pid, folded with every current footprint the
/// host has read (`OwnFootprintIsland.swift`, PN 4.4; CR-W13-6), so no tool inspects the host from outside (CR-W12-10
/// did the same for the app). The kernel keeps the mark itself, so a peak that lasts a millisecond is never missed,
/// which a sampler polling the current footprint every half second did (BB-A22's peaks swung by 20 MB between runs);
/// the kernel moves the mark late, by a page or a few hundred KB, which the host's fold covers.
enum FootprintPeak {
    /// The highest physical footprint `host` has had, in bytes; throws when the host cannot answer, answers no mark, or
    /// answers a mark below its current footprint, which the host's fold never does.
    static func of(_ host: SystemHost) async throws(FootprintPeakError) -> Int64 {
        let reading: HostFootprintReading
        do {
            reading = try await host.footprintReading()
        } catch {
            throw .unanswered(String(describing: error))
        }
        guard reading.lifetimeMaximum > 0, reading.lifetimeMaximum >= reading.bytes else {
            throw .implausible(reading)
        }
        return reading.lifetimeMaximum
    }
}

/// Why a footprint peak could not be read.
enum FootprintPeakError: Error {
    /// The host's `footprint` line failed.
    case unanswered(String)
    /// The host answered a mark of zero, or one below its current footprint: a host whose `footprint` line passed the
    /// kernel's late maximum through without the fold.
    case implausible(HostFootprintReading)
}
