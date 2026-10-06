import Foundation
import Testing

/// Runs a `SpillWorkload` in an exit-test child and returns its report, so the footprint bound measures one
/// process that does nothing but the workload.
///
/// `FootprintProbe` reads a whole process. In the test process, other suites of the target run at the same
/// time and their allocations land between the baseline and the peak; `.serialized` orders only the tests of
/// one suite. The child runs nothing else, so its growth is the reader's alone.
///
/// The child takes its baseline, tells the parent over a FIFO, and waits on a second FIFO before it reads.
/// In that window the parent may touch memory of its own (`ParentLoad`), which is how a test proves that
/// growth in the test process never reaches the measurement. Both FIFOs are opened read-write by the parent
/// first, so no open in either process blocks, and the parent ends its own wait when the child exits early.
enum IsolatedFootprint {
    /// The prefix of the stdout line that carries the child's JSON report.
    private static let reportMarker = "spill-workload-report="

    /// Writes the workload's body into `folder`, runs the workload in a child while the parent applies `load`,
    /// and returns the child's report with the parent's own footprint growth over the same window.
    static func measure(
        _ workload: SpillWorkload, in folder: URL, parentLoad load: ParentLoad
    ) async throws(IsolatedFootprintError) -> IsolatedMeasurement {
        let spill = folder.appending(path: "sync.json")
        do {
            try workload.writeBody(to: spill)
        } catch {
            throw .bodyUnwritable(error.localizedDescription)
        }
        let channel = try ParentChannel(in: folder)
        let paths = ChildPaths(spill: spill, channel: channel.paths)
        let child = Task { () -> ExitTest.Result? in
            let result = await runChild(workload, paths: paths)
            channel.endWaitForBaseline()
            return result
        }
        let window = await channel.parentWindow(applying: load)
        let output = await child.value?.standardOutputContent ?? []
        let parentGrowth = try window.finish()
        channel.close()
        return IsolatedMeasurement(report: try report(in: output), parentGrowth: parentGrowth)
    }

    /// Starts the child, which measures its baseline, hands over to the parent, runs the workload and prints
    /// its report.
    private static func runChild(_ workload: SpillWorkload, paths: ChildPaths) async -> ExitTest.Result? {
        await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            [workload = workload as SpillWorkload, paths = paths as ChildPaths] in
            let probe = FootprintProbe()
            let baseline = try probe.physicalFootprint()
            try ChildChannel(paths: paths.channel).handOver()
            let report = try workload.run(spill: URL(filePath: paths.spill), baseline: baseline, probe: probe)
            print(IsolatedFootprint.reportMarker + String(decoding: report, as: UTF8.self))
        }
    }

    /// The JSON report line of the child's stdout.
    private static func report(in output: [UInt8]) throws(IsolatedFootprintError) -> Data {
        let line = String(decoding: output, as: UTF8.self).split(separator: "\n").first { $0.hasPrefix(reportMarker) }
        guard let line else { throw .reportMissing }
        return Data(line.dropFirst(reportMarker.count).utf8)
    }
}

/// What the parent process does while the child measures.
enum ParentLoad: Sendable {
    /// Nothing beyond what the rest of the test target happens to do.
    case idle
    /// Touches this many bytes after the child's baseline and holds them until the child exited.
    case touching(bytes: Int)
}

/// The child's report and how far the parent's own footprint rose while the child measured.
struct IsolatedMeasurement {
    /// The workload's JSON report.
    let report: Data
    /// The parent's footprint growth from the child's baseline to the child's exit.
    let parentGrowth: UInt64
}

/// The paths the child needs, passed as `Codable` captures of the exit test.
private struct ChildPaths: Codable, Sendable {
    /// The spill file to read.
    let spill: String
    /// The two FIFOs of the handover.
    let channel: ChannelPaths

    /// The paths of `spill` and `channel`.
    init(spill: URL, channel: ChannelPaths) {
        self.spill = spill.path(percentEncoded: false)
        self.channel = channel
    }
}

/// The two FIFOs of the handover between child and parent.
private struct ChannelPaths: Codable, Sendable {
    /// Child to parent: the baseline is taken.
    let baseline: String
    /// Parent to child: read now.
    let proceed: String
}

/// The bytes written to the FIFOs.
private enum ChannelByte {
    /// The child took its baseline.
    static let baselineTaken = Data("B".utf8)
    /// The child exited without a handover; written by the parent to itself.
    static let childGone = Data("X".utf8)
    /// The child may start reading.
    static let proceed = Data("G".utf8)
}

/// The parent's ends of the handover FIFOs, both opened read-write so no open or write blocks.
private struct ParentChannel: Sendable {
    /// The paths the child opens.
    let paths: ChannelPaths
    /// The baseline FIFO, read by the parent.
    private let baseline: FileHandle
    /// The proceed FIFO, written by the parent.
    private let proceed: FileHandle

    /// Creates both FIFOs in `folder` with `/usr/bin/mkfifo` and opens them.
    init(in folder: URL) throws(IsolatedFootprintError) {
        let baselineURL = folder.appending(path: "baseline.fifo")
        let proceedURL = folder.appending(path: "proceed.fifo")
        paths = ChannelPaths(baseline: baselineURL.path(percentEncoded: false), proceed: proceedURL.path(percentEncoded: false))
        try Self.makeFIFOs(at: [paths.baseline, paths.proceed])
        do {
            baseline = try FileHandle(forUpdating: baselineURL)
            proceed = try FileHandle(forUpdating: proceedURL)
        } catch {
            throw .channelUnavailable(error.localizedDescription)
        }
    }

    /// Waits for the child's baseline, then applies `load` and lets the child read. A child that exited first
    /// gets no load and no go.
    func parentWindow(applying load: ParentLoad) async -> ParentWindow {
        guard await waitForBaseline() == ChannelByte.baselineTaken else {
            return ParentWindow(start: .failure(.childExitedBeforeHandover), held: [])
        }
        let start = Result { () throws(FootprintProbeError) -> UInt64 in try FootprintProbe().physicalFootprint() }
            .mapError(IsolatedFootprintError.parentUnmeasurable)
        let held: [UInt8] = switch load {
        case .idle: []
        case .touching(let bytes): [UInt8](repeating: 1, count: bytes)
        }
        let sent = Result { try proceed.write(contentsOf: ChannelByte.proceed) }
        if case .failure(let error) = sent {
            return ParentWindow(start: .failure(.channelUnavailable(error.localizedDescription)), held: held)
        }
        return ParentWindow(start: start, held: held)
    }

    /// Unblocks `waitForBaseline` once the child has exited, whether or not it handed over.
    func endWaitForBaseline() {
        try? baseline.write(contentsOf: ChannelByte.childGone)
    }

    /// Closes both FIFOs; their files go with the scratch folder.
    func close() {
        try? baseline.close()
        try? proceed.close()
    }

    /// The first byte of the baseline FIFO, read on a thread of its own because the read blocks.
    private func waitForBaseline() async -> Data {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            Thread.detachNewThread { [baseline] in
                continuation.resume(returning: (try? baseline.read(upToCount: 1)) ?? Data())
            }
        }
    }

    /// Runs `/usr/bin/mkfifo` on `paths`.
    private static func makeFIFOs(at paths: [String]) throws(IsolatedFootprintError) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/mkfifo")
        process.arguments = paths
        do {
            try process.run()
        } catch {
            throw .channelUnavailable(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw .channelUnavailable("mkfifo exited with status \(process.terminationStatus)")
        }
    }
}

/// The parent's side of the measuring window: its footprint at the child's baseline and the memory it holds.
private struct ParentWindow {
    /// The parent's footprint when the child took its baseline.
    let start: Result<UInt64, IsolatedFootprintError>
    /// The memory the parent touched for the window, held until `finish`.
    let held: [UInt8]

    /// The parent's growth since `start`, measured while `held` is still alive.
    func finish() throws(IsolatedFootprintError) -> UInt64 {
        let start = try start.get()
        let end: UInt64
        do {
            end = try withExtendedLifetime(held) { () throws(FootprintProbeError) -> UInt64 in
                try FootprintProbe().physicalFootprint()
            }
        } catch {
            throw .parentUnmeasurable(error)
        }
        return end - min(end, start)
    }
}

/// The child's ends of the handover FIFOs.
private struct ChildChannel {
    /// The FIFO paths the parent created.
    let paths: ChannelPaths

    /// Tells the parent the baseline is taken and waits for its go.
    func handOver() throws(IsolatedFootprintError) {
        do {
            let baseline = try FileHandle(forWritingTo: URL(filePath: paths.baseline))
            try baseline.write(contentsOf: ChannelByte.baselineTaken)
            try baseline.close()
            let proceed = try FileHandle(forReadingFrom: URL(filePath: paths.proceed))
            let go = try proceed.read(upToCount: 1)
            try proceed.close()
            guard go == ChannelByte.proceed else { throw IsolatedFootprintError.parentWithheldGo }
        } catch let error as IsolatedFootprintError {
            throw error
        } catch {
            throw .channelUnavailable(error.localizedDescription)
        }
    }
}

/// Why an isolated measurement failed.
enum IsolatedFootprintError: Error {
    /// The spill body could not be written.
    case bodyUnwritable(String)
    /// A FIFO could not be created, opened, read or written.
    case channelUnavailable(String)
    /// The child exited before it took its baseline; its exit test records why.
    case childExitedBeforeHandover
    /// The child read something other than the go byte.
    case parentWithheldGo
    /// The parent's own footprint could not be measured.
    case parentUnmeasurable(FootprintProbeError)
    /// The child's stdout held no report line.
    case reportMissing
}
