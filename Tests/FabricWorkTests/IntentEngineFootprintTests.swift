import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// What the engine holds while it reconciles over the live intents of a large catch-up (backbone 9.1; DC 5.2): a
/// reconcile reads every live row, and during BB-A22's catch-up thousands of intents are live and a reconcile follows
/// every batch of commits. Measured in an exit-test child, because the other suites of the target share this process.
@Suite(.serialized, .scratchDirectory)
struct IntentEngineFootprintTests {
    /// The prefix of the line the child prints its report behind.
    static let reportMarker = "engine-footprint-report="

    /// Twenty thousand pending intents with no network path (so none starts) and forty reconciles over them raise the
    /// child's footprint high-water mark by less than 14 MB (8.5 to 10.3 MB measured: about the rows of one
    /// snapshot), because a reconcile reorders the rows it read in place and keeps only their identifiers, and the
    /// engine keeps no copy between reconciles. When each reconcile also built a dictionary of every live header,
    /// copied the rows to put them in start order and kept the last snapshot's rows until the next one, the mark rose
    /// by 17.6 to 21.5 MB.
    @Test(.timeLimit(.minutes(5)))
    func reconcilesOverTwentyThousandLiveIntentsHoldOneSnapshotOfRows() async throws {
        // Arrange
        let marker = Self.reportMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let report = try await EngineFootprintWorkload.run(intents: 20_000, reconciles: 40)
            print(IntentEngineFootprintTests.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let report = try JSONDecoder().decode(EngineFootprintReport.self, from: Data(line.dropFirst(marker.count).utf8))

        // Assert
        #expect(report.reconciles >= 41)
        #expect(report.started == 0)
        #expect(report.growth < 14_000_000, "footprint high-water mark rose by \(report.growth) bytes")
    }
}

/// An engine over `intents` pending room creations with the path unsatisfied, poked into `reconciles` more
/// reconciles after its first; runs in an exit-test child.
enum EngineFootprintWorkload {
    /// Builds the store, runs the reconciles and reports the high-water mark's growth across them.
    static func run(intents: Int, reconciles: Int) async throws -> EngineFootprintReport {
        try await withScratchDirectory(named: "engine-footprint") { _ in
            let fixture = try WorkFixture.fresh()
            let server = FakeServer()
            let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: TestConditions(path: .unsatisfied))
            try await CatchUpIntents.insert(intents, through: harness)
            let running = harness.startEngine()
            try await eventually("the first reconcile", timeout: .seconds(120)) { await running.engine.statistics.reconciles >= 1 }
            let probe = PeakFootprint()
            let baseline = try probe.peak()
            for poke in 1...reconciles {
                let before = await running.engine.statistics.reconciles
                _ = try await running.engine.cancel(IntentID.random())
                try await eventually("reconcile \(poke)", timeout: .seconds(60)) { await running.engine.statistics.reconciles > before }
            }
            let peak = try probe.peak()
            let done = await running.engine.statistics.reconciles
            await running.stop()
            let started = await server.rooms.count
            return EngineFootprintReport(reconciles: done, started: started, baseline: baseline, peak: peak)
        }
    }
}

/// What the child saw.
struct EngineFootprintReport: Codable, Sendable {
    /// The reconciles the engine ran.
    let reconciles: Int
    /// The rooms the fake server created (none may start without a path).
    let started: Int
    /// `phys_footprint_peak` after the first reconcile.
    let baseline: UInt64
    /// `phys_footprint_peak` after the last one.
    let peak: UInt64

    /// How far the reconciles raised the high-water mark.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// The running process's `phys_footprint_peak`, read with `/usr/bin/footprint`; every failure throws, so a broken
/// probe never passes for a small footprint.
struct PeakFootprint {
    /// The highest physical footprint the process has had, in bytes.
    func peak() throws -> UInt64 {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier), "-f", "bytes", "--noCategories"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, let range = output.range(of: "phys_footprint_peak: ") else {
            throw PeakFootprintError.unreadable(output)
        }
        guard let bytes = UInt64(output[range.upperBound...].prefix { $0.isNumber }), bytes > 0 else {
            throw PeakFootprintError.unreadable(output)
        }
        return bytes
    }
}

/// Why the footprint could not be read.
enum PeakFootprintError: Error {
    /// The tool failed or printed no peak.
    case unreadable(String)
}
