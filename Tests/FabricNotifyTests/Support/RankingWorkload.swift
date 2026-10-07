import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratch
import Foundation

/// A catch-up response large enough that holding every evaluated candidate during the final segment's ranking shows
/// in the process footprint (PN 1.7.5; backbone 9.1; BB-A22): 150 rooms of 20 messages with 8 KB bodies, applied as
/// segments of 10 rooms, the last one advancing the position and ranking all 3,000 pending candidates at once.
///
/// It runs in an exit-test child and prints a `RankingFootprintReport` behind `reportMarker`, so the footprint it
/// reads is the child's alone. The bound reads `phys_footprint_peak`, the kernel's high-water mark of the process's
/// physical footprint, before and after the final segment: no sampling, so a short peak inside the transaction is
/// never missed.
enum RankingWorkload {
    /// Rooms in the response.
    static let rooms = 150
    /// Messages per room.
    static let eventsPerRoom = 20
    /// Rooms per segment.
    static let roomsPerSegment = 10
    /// The size of each message body, so each evaluated candidate holds kilobytes of content.
    static let bodyBytes = 8_192
    /// The sender of every message.
    static let alice = try! UserId("@alice:example.org")
    /// The third member of every room, so no room is a two-member room.
    static let bob = try! UserId("@bob:example.org")
    /// The age of every message: an hour, so each is a catch-up candidate young enough for an individual slot.
    static let hour: Int64 = 60 * 60 * 1_000
    /// The prefix of the report line the child prints.
    static let reportMarker = "ranking-footprint-report="

    /// Builds the store, applies the response and reports the final segment's footprint growth and decisions.
    static func run() async throws -> RankingFootprintReport {
        try await withScratchDirectory(named: "ranking") { _ in
            let fixture = try await LedgerFixture.make()
            let roomIds = try (0..<rooms).map { index in try RoomId("!ranked\(index):example.org") }
            for room in roomIds {
                try await fixture.createRoom(room, members: [alice, bob])
            }
            let body = String(repeating: "x", count: bodyBytes)
            let segments = stride(from: 0, to: rooms, by: roomsPerSegment).map { start in Array(roomIds[start..<min(start + roomsPerSegment, rooms)]) }
            let probe = PeakFootprint()
            var baseline: UInt64 = 0
            for (index, segment) in segments.enumerated() {
                let timelines = segment.map { room in
                    RoomTimeline(
                        room: room, events: (0..<eventsPerRoom).map { TestEvent.text("$\(room.rawValue.dropFirst())_\($0)", from: alice, body, age: hour) },
                        limited: false)
                }
                let isLast = index == segments.count - 1
                if isLast {
                    baseline = try probe.peak()
                }
                try await fixture.syncMany(timelines, origin: LedgerOrigins.catchUp(isLast ? .final(index: index) : .partial(index: index)))
            }
            let peak = try probe.peak()
            let report = try await decisions(fixture, rooms: roomIds, baseline: baseline, peak: peak)
            await fixture.release()
            return report
        }
    }

    /// The decisions the ranking wrote, with the footprint readings.
    private static func decisions(_ fixture: LedgerFixture, rooms: [RoomId], baseline: UInt64, peak: UInt64) async throws -> RankingFootprintReport {
        var individual = 0
        var summaries = 0
        for presented in try await fixture.presented() {
            switch try presented.row.identifier.parts.subject {
            case .event: individual += 1
            case .summary: summaries += 1
            case .invite, .ring, .missedCall, .alert: break
            }
        }
        var summarised = 0
        var pending = 0
        for room in rooms {
            for candidate in try await fixture.candidates(room) {
                switch candidate.state {
                case .summarised: summarised += 1
                case .pendingCatchUp: pending += 1
                case .awaitingDecryption, .awaitingContext, .placeholderShown, .shown, .withdrawn, .suppressed: break
                }
            }
        }
        return RankingFootprintReport(individual: individual, summaries: summaries, summarised: summarised, pending: pending, baseline: baseline, peak: peak)
    }
}

/// What the child saw: the final segment's decisions and the footprint high-water mark around it.
struct RankingFootprintReport: Codable, Sendable {
    /// Individually presented catch-up events.
    let individual: Int
    /// Summary notifications.
    let summaries: Int
    /// Candidates counted by a summary.
    let summarised: Int
    /// Candidates still pending after the final segment.
    let pending: Int
    /// `phys_footprint_peak` before the final segment.
    let baseline: UInt64
    /// `phys_footprint_peak` after it.
    let peak: UInt64

    /// How far the final segment raised the high-water mark.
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
