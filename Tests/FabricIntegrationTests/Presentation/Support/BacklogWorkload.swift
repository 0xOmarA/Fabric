import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// A backlog of first presents large enough that a pass holding a header per live row shows in the process footprint
/// (PN 1.8.3; backbone 9.1; BB-A22): 60 rooms of 400 messages decided live, then the reconciler's passes post them
/// 64 at a time through a `RecordingPresenter` over a journal file, as a `FabricHost` agent does.
///
/// It runs in an exit-test child and prints a `BacklogFootprintReport` behind `reportMarker`, so the footprint it
/// reads is the child's alone. The bound reads the lifetime maximum of `phys_footprint`, the kernel's high-water
/// mark of the process's physical footprint, after the backlog is decided and after the passes: no sampling, so a
/// short peak inside a pass is never missed.
enum BacklogWorkload {
    /// Rooms in the backlog.
    static let rooms = 60
    /// Messages per room.
    static let eventsPerRoom = 400
    /// Messages per live segment.
    static let eventsPerSegment = 100
    /// The sender of every message, the other member of every room.
    static let bob = try! UserId("@bob:example.org")
    /// The prefix of the report line the child prints.
    static let reportMarker = "backlog-footprint-report="

    /// Decides the backlog under `folder`, posts it, and reports the passes' footprint growth.
    static func run(folder: URL) async throws -> BacklogFootprintReport {
        let center = SharedNotificationCenter(file: folder.appending(path: "notification-center.jsonl"))
        let fixture = try await PosterFixture.make(center: center)
        try await fixture.reconciler.prepare()
        for index in 0..<rooms {
            let room = try RoomId("!backlog\(index):example.org")
            try await fixture.createRoom(room, members: [bob])
            for segment in 0..<(eventsPerRoom / eventsPerSegment) {
                let events = (0..<eventsPerSegment).map { offset in
                    PosterEvent.text("$r\(index)s\(segment)m\(offset)", from: bob, "message \(offset) of segment \(segment) in room \(index)")
                }
                try await fixture.sync(room, events)
            }
        }
        let probe = BacklogPeak()
        let baseline = try probe.peak()
        var passes = 0
        var added = 0
        while true {
            let outcome = try await fixture.reconciler.pass()
            passes += 1
            added += outcome.added.count
            guard case .immediately = outcome.next else {
                break
            }
        }
        let peak = try probe.peak()
        let delivered = try center.listing().delivered.count
        await fixture.release()
        return BacklogFootprintReport(delivered: delivered, added: added, passes: passes, baseline: baseline, peak: peak)
    }
}

/// What the child saw: the backlog posted and the footprint high-water mark around the passes.
struct BacklogFootprintReport: Codable, Sendable {
    /// Notifications the center lists at the end.
    let delivered: Int
    /// Adds the passes made.
    let added: Int
    /// Passes run.
    let passes: Int
    /// The footprint's lifetime maximum before the passes.
    let baseline: UInt64
    /// The footprint's lifetime maximum after them.
    let peak: UInt64

    /// How far the passes raised the high-water mark.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// The running process's footprint high-water mark (`ri_lifetime_max_phys_footprint`), read in-process by
/// `ProcessFootprint` (`proc_pid_rusage` on its own pid), so no tool inspects the test process from outside; every
/// failure throws, so a broken reading never passes for a small footprint.
struct BacklogPeak {
    /// The highest physical footprint the process has had, in bytes.
    func peak() throws(ProcessFootprintFailure) -> UInt64 {
        try ProcessFootprint.read().lifetimeMaximum
    }
}
