import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import Foundation
import Synchronization

/// A large `/sync` body delivered to a `ResponseCollector` the way URLSession delivers it, for the collector's
/// footprint bound (backbone 2.1; BB-A22).
///
/// The body is 20 MiB, the size of the catch-up response that took the agent from about 9 MB to 32 MB, delivered in
/// fresh 64 KiB `Data` chunks with no `Content-Length` (a streamed or compressed response), so the collector holds
/// the body in memory until it passes the 4 MiB threshold and spills it. An exit-test child runs the delivery and
/// prints a `CollectorFootprintReport`, so the footprint it samples is that of a process doing nothing else.
enum CollectorWorkload {
    /// The body size.
    static let bodyBytes = 20 * 1_024 * 1_024
    /// The size of each delivered chunk.
    static let chunkBytes = 64 * 1_024
    /// The prefix of the stdout line that carries the child's report.
    static let reportMarker = "collector-footprint-report="

    /// Delivers the body to a collector spilling into `folder`, sampling the footprint after every 256 KiB, and
    /// returns the report.
    static func deliver(folder: String) throws -> CollectorFootprintReport {
        let probe = NetChildFootprint()
        let root = URL(filePath: folder)
        let plan = SpillPlan(
            threshold: SpillLocation.threshold, partial: root.appending(path: "sync.json.partial"), complete: root.appending(path: "sync.json"))
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let baseline = try probe.current()
        var peak = baseline
        collector.received(head: try response(fields: [:]))
        for index in 0..<(bodyBytes / chunkBytes) {
            collector.received(data: Data(repeating: UInt8(ascii: "a") &+ UInt8(truncatingIfNeeded: index % 26), count: chunkBytes))
            if index % 4 == 3 {
                peak = max(peak, try probe.current())
            }
        }
        collector.finished(error: nil)
        let body: JSONBody? =
            switch observer.completion {
            case .some(.response(let response)): response.body
            case .some(.failed), .some(.cancelled), .none: nil
            }
        let spilled: Int
        let held: Int
        switch body {
        case .some(.source(let source)):
            spilled = source.byteCount
            held = 0
        case .some(.memory(let bytes)):
            spilled = 0
            held = bytes.count
        case .none:
            spilled = 0
            held = 0
        }
        return CollectorFootprintReport(spilledBytes: spilled, memoryBytes: held, baseline: baseline, peak: peak)
    }

    /// A 200 response to a `/sync` request carrying `fields`.
    static func response(fields: [String: String]) throws -> HTTPURLResponse {
        guard
            let url = URL(string: "https://example.org/_matrix/client/v3/sync"),
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields)
        else {
            throw CollectorWorkloadError.unbuildableResponse
        }
        return response
    }
}

/// What the child saw: where the body ended up and the footprint.
struct CollectorFootprintReport: Codable, Sendable {
    /// The size of the spilled body file; zero when the body stayed in memory or the exchange failed.
    let spilledBytes: Int
    /// The size of the body held in memory; zero when it spilled or the exchange failed.
    let memoryBytes: Int
    /// The footprint before the response head arrived.
    let baseline: UInt64
    /// The highest footprint sampled while the body arrived.
    let peak: UInt64

    /// How far the footprint rose above the baseline; zero when it only fell.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// A transport observer that keeps the completion and the received byte count.
final class RecordingObserver: TransportObserver {
    /// What was reported.
    private let state = Mutex(RecordedExchange())

    /// The completion, once reported.
    var completion: TransportCompletion? { state.withLock { $0.completion } }
    /// The body bytes reported so far.
    var receivedBytes: Int { state.withLock { $0.receivedBytes } }

    /// The head arrived; nothing to keep.
    func transportReceivedHead() {}

    /// Adds `byteCount` to the received bytes.
    func transportReceived(byteCount: Int) {
        state.withLock { $0.receivedBytes += byteCount }
    }

    /// Uploads are not observed here.
    func transportSent(totalBytes: Int64) {}

    /// Keeps the completion.
    func transportFinished(_ completion: TransportCompletion) {
        state.withLock { $0.completion = completion }
    }
}

/// The mutable part of a `RecordingObserver`.
private struct RecordedExchange {
    /// The completion, once reported.
    var completion: TransportCompletion?
    /// The body bytes reported so far.
    var receivedBytes = 0
}

/// The physical footprint of the running process, read with `/usr/bin/footprint` (the figure backbone 9.1's budgets
/// name); every failure throws, so a broken probe never passes for a small footprint.
struct NetChildFootprint {
    /// The current physical footprint in bytes.
    func current() throws -> UInt64 {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier), "-f", "bytes", "--noCategories"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, let range = output.range(of: "Footprint: ") else {
            throw CollectorWorkloadError.unreadableFootprint(output)
        }
        guard let bytes = UInt64(output[range.upperBound...].prefix { $0.isNumber }), bytes > 0 else {
            throw CollectorWorkloadError.unreadableFootprint(output)
        }
        return bytes
    }
}

/// Why the workload could not run.
enum CollectorWorkloadError: Error {
    /// Foundation refused the test response.
    case unbuildableResponse
    /// The footprint tool failed or printed no footprint.
    case unreadableFootprint(String)
}
