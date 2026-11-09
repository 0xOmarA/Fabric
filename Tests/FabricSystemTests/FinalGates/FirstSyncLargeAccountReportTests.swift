import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// ES-B18's headless companion `host.firstSyncLargeAccount` (ES 1.10, backbone 9.1; attacks R2-PERFORMANCE-09,
/// R3-PERFORMANCE-05; PLAN W13.2): the first sign-in to a large account, the measurement the owner's sliding-sync decision
/// depends on, without a window. ES-B18 itself, `app.firstSyncLargeAccount`, is the bundle's window on the same account
/// (`AppGuiReportTests/appFirstSyncLargeAccountReport`, `gui`), which times the room list's rows on screen. A reporting row
/// (owner decision 18, docs/TESTING.md rule 4): its times go into the release report beside their targets and never
/// fail a run; a miss is reported to the owner as that decision's trigger, never tuned away. Its main-thread clause is
/// ES-B16's count, which gates in the normal suites (`CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`,
/// `CatchUpRoomListTests/firstFrameShowsExactlyOnePageOfRoomsFromOneRead`).
///
/// An app-role host signs in to the seeded large account (`LargeAccount`: 3,000 rooms, 200 encrypted rooms of 300
/// members, a recent message in every room) on a tuwunel of its own (`OwnedServerProcessRig`, loopback, real server
/// compute, no synthetic delay), and the clock starts when the host has the account's token. Reported: the time until
/// the account store lists 60 rooms in the room list's order (`room_list_entry`, the rows the list's first page reads;
/// target 10 s), the time until the store is `initialized` (the skeleton's final segment committed; target 120 s), and
/// the time until the host is at rest, the bootstrap plan's room snapshots included. Weaker than ES 1.10's scenario and
/// said so: the host draws no window, so "rendered" is read as "in the rows the first page reads"; it runs without a
/// bundled app or a keychain item, so it reports while the window's leg waits. The store is read from outside the host with
/// `sqlite3 -readonly` while the host syncs, every 100 ms until both are seen or the rig is at rest: this report's own
/// poll, which no gating test uses.
///
/// The test fails only when the store never lists 60 rooms or never becomes `initialized`. Only `scripts/test.sh report`
/// runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct FirstSyncLargeAccountReportTests {
    /// The rooms the room list's first page shows (ES-B18's "first 60 rooms").
    static let firstPage = 60

    /// The first sign-in to the large account, timed from the token to 60 listed rooms, to `initialized` and to rest.
    @Test
    func firstSyncLargeAccountReport() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "system")

        // Act
        let run = try await OwnedServerProcessRig.with(variant: large.variant) { rig in
            try await FirstSyncLargeAccount.run(large.manifest, on: rig, firstPage: Self.firstPage)
        }
        FileHandle.standardOutput.write(Data("ES-B18 diagnostics: \(run.listedAtRest) rooms listed at rest of \(large.manifest.rooms.count) seeded\n".utf8))

        // Assert
        let firstRooms = try #require(run.firstRooms, "the store never listed \(Self.firstPage) rooms")
        let initialized = try #require(run.initialized, "the store never became initialized")
        #expect(run.listedAtRest >= Self.firstPage)
        try ReportRun.record(
            try ReportFigure(scenario: "host.firstSyncLargeAccount.firstRooms", durations: [firstRooms], target: FigureTarget(.p95, limit: 10_000_000_000)))
        try ReportRun.record(
            try ReportFigure(scenario: "host.firstSyncLargeAccount.initialized", durations: [initialized], target: FigureTarget(.p95, limit: 120_000_000_000)))
        try ReportRun.record(try ReportFigure(scenario: "host.firstSyncLargeAccount.atRest", durations: [run.atRest]))
    }
}

/// The ES-B18 scenario on a rig over the large account's server.
enum FirstSyncLargeAccount {
    /// The interval of the report's reads of the store.
    static let pollInterval = Duration.milliseconds(100)

    /// Launches an app-role host, hands it the token of `manifest`'s account, and times its first sync until the rig is at
    /// rest.
    static func run(_ manifest: LargeAccountManifest, on rig: OwnedServerProcessRig, firstPage: Int) async throws -> FirstSyncRun {
        let app = try await rig.launch(.app)
        let clock = ContinuousClock()
        let start = clock.now
        let account = try await rig.signIn(manifest.main, through: app)
        let store = StoreRows(file: rig.root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory))
        let rested = Mutex(false)
        let settling = Task {
            defer { rested.withLock { $0 = true } }
            try await rig.settle()
        }
        var firstRooms: Duration?
        var initialized: Duration?
        while true {
            let atRest = rested.withLock { $0 }
            if firstRooms == nil, (try? store.integer("SELECT COUNT(*) FROM room_list_entry")) ?? 0 >= Int64(firstPage) {
                firstRooms = start.duration(to: clock.now)
            }
            if initialized == nil, (try? store.integer("SELECT lifecycle FROM store_meta")) == 3 {
                initialized = start.duration(to: clock.now)
            }
            guard (firstRooms == nil || initialized == nil) && !atRest else {
                break
            }
            try await clock.sleep(for: pollInterval)
        }
        try await settling.value
        let atRest = start.duration(to: clock.now)
        let listed = (try? store.integer("SELECT COUNT(*) FROM room_list_entry")) ?? 0
        try await app.quit()
        return FirstSyncRun(firstRooms: firstRooms, initialized: initialized, atRest: atRest, listedAtRest: listed)
    }
}

/// What ES-B18's run measured, each time from the token.
struct FirstSyncRun: Sendable {
    /// Until the store listed the first page of rooms.
    let firstRooms: Duration?
    /// Until the store was `initialized`.
    let initialized: Duration?
    /// Until the rig was at rest.
    let atRest: Duration
    /// The rooms the store listed at rest.
    let listedAtRest: Int64
}
