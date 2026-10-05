import FabricTestScratch
import Foundation

/// Reads this test process's physical footprint (the figure Activity Monitor and `footprint` report) by
/// running `/usr/bin/footprint` on its own pid.
///
/// The footprint bounds of the stream reader need a measurement, and the in-process route
/// (`proc_pid_rusage`) needs `unsafe` pointer rebinding, which lint L2 confines to the BB 1.6 island files.
/// The tool reads another process of the same user without privileges, and every failure throws, so a
/// broken probe can never pass for an unchanged footprint.
struct FootprintProbe {
    /// The tool that measures the footprint.
    private let tool = URL(filePath: "/usr/bin/footprint")
    /// The process measured: this one.
    private let pid = ProcessInfo.processInfo.processIdentifier

    /// The current physical footprint in bytes.
    ///
    /// The tool's report lives in a scratch scope of its own, so the file is gone when the measurement ends.
    func physicalFootprint() throws(FootprintProbeError) -> UInt64 {
        do {
            return try withScratchDirectory(named: "footprint") { (folder: URL) throws(FootprintProbeError) -> UInt64 in
                try measure(reportAt: folder.appending(path: "footprint.json"))
            }
        } catch {
            throw error.folded { .scratchUnavailable($0) }
        }
    }

    /// Runs the tool on this process, writing its JSON report to `report`, and reads the footprint from it.
    private func measure(reportAt report: URL) throws(FootprintProbeError) -> UInt64 {
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--pid", String(pid), "--noCategories", "--json", report.path(percentEncoded: false)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw .launchFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw .toolFailed(status: process.terminationStatus)
        }
        let decoded: FootprintReport
        do {
            decoded = try JSONDecoder().decode(FootprintReport.self, from: Data(contentsOf: report))
        } catch {
            throw .unreadableReport(error.localizedDescription)
        }
        guard let entry = decoded.processes.first(where: { $0.pid == pid }) else {
            throw .processMissing(pid: pid)
        }
        guard entry.auxiliary.physicalFootprint > 0 else {
            throw .implausibleFootprint
        }
        return entry.auxiliary.physicalFootprint
    }
}

/// The parts of `footprint --json` output the probe reads.
private struct FootprintReport: Decodable {
    /// One entry per measured process.
    let processes: [FootprintProcess]
}

/// One measured process in a footprint report.
private struct FootprintProcess: Decodable {
    /// The measured pid.
    let pid: Int32
    /// The kernel's accounting figures.
    let auxiliary: FootprintAuxiliary
}

/// The kernel's footprint figures for one process.
private struct FootprintAuxiliary: Decodable {
    /// `phys_footprint`, the same counter `proc_pid_rusage` reports as `ri_phys_footprint`.
    let physicalFootprint: UInt64

    /// The report's key spelling.
    private enum CodingKeys: String, CodingKey {
        /// The current footprint.
        case physicalFootprint = "phys_footprint"
    }
}

/// Why the footprint could not be measured.
enum FootprintProbeError: Error {
    /// `/usr/bin/footprint` could not be started.
    case launchFailed(String)
    /// The tool exited unsuccessfully or was killed.
    case toolFailed(status: Int32)
    /// The JSON report was missing or did not have the expected shape.
    case unreadableReport(String)
    /// The report did not include this process.
    case processMissing(pid: Int32)
    /// The report gave a zero footprint, which no running process has.
    case implausibleFootprint
    /// The scratch facility could not provide a folder for the report.
    case scratchUnavailable(ScratchFailure)
}
