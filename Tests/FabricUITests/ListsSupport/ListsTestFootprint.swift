import FabricTestScratch
import Foundation

/// Reads this test process's physical footprint by running `/usr/bin/footprint` on its own pid (ES 1.10: footprint
/// comes from the OS tool, so no measurement code needs `unsafe`); every failure throws, so a broken probe never
/// passes for a small footprint.
struct ListsFootprint {
    /// This process.
    private let pid = ProcessInfo.processInfo.processIdentifier

    /// The current physical footprint in bytes.
    func physicalFootprint() throws -> UInt64 {
        let folder = try TestScratch.newFolder(named: "footprint")
        let report = folder.appending(path: "footprint.json")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(pid), "--noCategories", "--json", report.path(percentEncoded: false)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw ListsFootprintError.toolFailed(process.terminationStatus)
        }
        let decoded = try JSONDecoder().decode(ListsFootprintReport.self, from: Data(contentsOf: report))
        guard let entry = decoded.processes.first(where: { $0.pid == pid }), entry.auxiliary.physicalFootprint > 0 else {
            throw ListsFootprintError.processMissing
        }
        return entry.auxiliary.physicalFootprint
    }
}

/// The parts of a `footprint --json` report read.
private struct ListsFootprintReport: Decodable {
    /// One entry per process.
    let processes: [ListsFootprintProcess]
}

/// One process of a report.
private struct ListsFootprintProcess: Decodable {
    /// Its pid.
    let pid: Int32
    /// The kernel's figures.
    let auxiliary: ListsFootprintFigures
}

/// The kernel's footprint figures.
private struct ListsFootprintFigures: Decodable {
    /// `phys_footprint`.
    let physicalFootprint: UInt64

    /// The report's key spelling.
    private enum CodingKeys: String, CodingKey {
        /// The current footprint.
        case physicalFootprint = "phys_footprint"
    }
}

/// Why the footprint could not be read.
enum ListsFootprintError: Error {
    /// The tool exited unsuccessfully.
    case toolFailed(Int32)
    /// The report did not include this process.
    case processMissing
}
