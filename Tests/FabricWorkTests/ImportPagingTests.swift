import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The importer's page size and its wakeups (backbone 4.2, 6.6; DC 5.6): paging is exercised with a page of two rows,
/// and a submission wakes a running importer through its trigger with no timer involved.
@Suite(.scratchDirectory) struct ImportPagingTests {
    /// With a page of two rows, three commands are read in two pages, the second starting after the first page's last
    /// row, and all three are imported by the one call.
    @Test func importerReadsTheInboxInPagesOfTheInjectedSize() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let commands = try (1...3).map { index in
            try Command(CreateRoomCommand(key: "paged-\(index)"), lane: .independent, origin: .ui)
        }
        for command in commands {
            _ = try await submitter.submit(command)
        }
        let recording = PageRecordingInbox(inbox)
        let owner = try await fixture.owner()
        let importer = CommandImporter(
            inbox: recording, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())), time: ManualTimeSource().timeSource,
            pageSize: try ImportPageSize(2))

        // Act
        let report = try await importer.importPending()

        // Assert
        #expect(recording.pages == [PageRead(from: .oldest, limit: 2), PageRead(from: .after(InboxSequence(value: 2)), limit: 2)])
        #expect(report.imported == commands.map(\.id))
        #expect(try await owner.allIntents().count == 3)
        #expect(try await readableRows(inbox).isEmpty)
    }

    /// A page holds at least one row, and production pages hold 256.
    @Test func pageOfNoRowsIsRefusedAndTheStandardPageHolds256() {
        // Arrange
        let standard = ImportPageSize.standard

        // Act
        let refusal = Result { () throws(ImportPageSizeError) -> ImportPageSize in try ImportPageSize(0) }

        // Assert
        #expect(standard.rows == 256)
        #expect(refusal == .failure(.notPositive(0)))
    }

    /// Commands submitted in this process wake the running importer through its trigger: once the work is quiescent
    /// every one is an intent and the inbox is empty, with only the five-minute safety net armed.
    @Test func submissionsWakeTheRunningImporterThroughItsTrigger() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let inbox = try await fixture.inbox()
        let trigger = ImportTrigger()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: trigger)
        let owner = try await fixture.owner()
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())), time: time.timeSource)
        let running = time.activity.throwingRoot("test.importer") { try await importer.run(wakeups: trigger.wakeups) }
        await time.settle()
        let intentsBefore = try await owner.allIntents().count
        let commands = try (1...3).map { index in
            try Command(CreateRoomCommand(key: "woken-\(index)"), lane: .independent, origin: .ui)
        }

        // Act
        for command in commands {
            _ = try await submitter.submit(command)
        }
        await time.settle()
        let intentsAfter = try await owner.allIntents().count
        let left = try await readableRows(inbox)
        let safetyNet = time.nextDeadline?.after
        running.cancel()
        _ = await running.result

        // Assert
        #expect(intentsBefore == 0)
        #expect(intentsAfter == 3)
        #expect(left.isEmpty)
        #expect(safetyNet == .seconds(300))
    }
}

/// One read of the inbox by the importer.
struct PageRead: Sendable, Equatable {
    /// Where it started.
    let from: InboxPosition
    /// The most rows it asked for.
    let limit: Int
}

/// The real inbox, recording every page read.
final class PageRecordingInbox: CommandInbox {
    /// The real inbox.
    private let inbox: InboxWriter
    /// The reads in order.
    private let reads = Mutex<[PageRead]>([])

    /// Wraps `inbox`.
    init(_ inbox: InboxWriter) {
        self.inbox = inbox
    }

    /// The reads so far.
    var pages: [PageRead] {
        reads.withLock { $0 }
    }

    /// Records the read and reads the real rows.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        reads.withLock { $0.append(PageRead(from: position, limit: limit)) }
        return try await inbox.entries(from: position, limit: limit)
    }

    /// Deletes in the real inbox.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure) {
        try await inbox.deleteImported(ids)
    }
}
