import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The recording presenter's reads of a shared journal file (PN 4.4): a presenter folds only the lines appended since
/// its last read, so listing the center on every reconciler pass does not re-read and re-decode every notification
/// ever added (the agent's footprint during a large catch-up, BB 9.1, BB-A22 measures the whole process); the list
/// names each delivered identifier once, in first-add order.
@Suite(.scratchDirectory)
struct CenterListingTests {
    /// The account's identifier prefix and store tag.
    static let prefix = "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7."

    /// A message request for event `event` of room 7.
    static func message(_ event: Int64) throws -> PresenterRequest {
        let destination = NotificationDestination(
            account: PosterFixture.account, target: .event(room: try RoomNid(7), event: try EventNid(event), threadRoot: nil))
        return PresenterRequest(
            identifier: try NotificationIdentifier("\(prefix)\(event).0"), threadIdentifier: "fab1.0123456789abcdef0123456789abcdef.g.7", category: .message,
            content: RenderedNotificationText(title: "Room", subtitle: nil, body: "message \(event)"), sound: .standard, interruption: .active,
            activation: ActivationURL(.notification(destination)), relevance: .twoMemberRoom, marker: .plain)
    }

    /// Overwrites the journal's first line in place with as many bytes of `x`, keeping its newline.
    static func scrambleFirstLine(of file: URL) throws {
        let bytes = Array(try Data(contentsOf: file))
        let length = bytes.firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: "x"), count: length))
    }

    /// A line rewritten after the presenter listed it is never read again: a later listing folds only the newer lines
    /// (another process's add included), while a full read of the journal now fails on the rewritten line; a
    /// notification re-added after its removal is listed once, at the end.
    @Test func listingFoldsOnlyTheLinesAppendedSinceTheLastRead() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "center").appending(path: "notification-center.jsonl")
        let presenter = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1]), label: "agent")
        let other = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1]), label: "app")
        let first = try Self.message(1)
        let second = try Self.message(2)
        let third = try Self.message(3)
        try await presenter.add(first)
        try await presenter.add(second)
        await presenter.remove([first.identifier])
        try await presenter.add(first)
        let listed = try await presenter.delivered()
        try Self.scrambleFirstLine(of: file)

        // Act
        try await other.add(third)
        let relisted = try await presenter.delivered()
        let fullRead = #expect(throws: CenterJournalError.self) { try SharedNotificationCenter(file: file).state() }

        // Assert
        #expect(listed.map(\.identifier) == [second.identifier, first.identifier])
        #expect(relisted.map(\.identifier) == [second.identifier, first.identifier, third.identifier])
        #expect(fullRead == .malformedLine)
    }

    /// A listing never waits for the journal's lock, which only appends take: while another process holds it in the
    /// middle of an add, a presenter lists the center and gets every complete line. When reads took the lock too, the
    /// app's first listing at launch parsed the whole journal of a large catch-up under it, and the yielding agent's
    /// last adds waited behind it (backbone 9.1 handover, BB-A22); this listing then hung until the runner's no-progress
    /// watchdog named it.
    @Test func listingDoesNotWaitForAnAppendHoldingTheJournalLock() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "center").appending(path: "notification-center.jsonl")
        let adder = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1]), label: "agent")
        let reader = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1]), label: "app")
        let first = try Self.message(1)
        try await adder.add(first)
        let appender = try FileHandle(forUpdating: file)
        defer { try? appender.close() }
        let locked = flock(appender.fileDescriptor, LOCK_EX)

        // Act
        let listed = try await reader.delivered()
        flock(appender.fileDescriptor, LOCK_UN)

        // Assert
        #expect(locked == 0)
        #expect(listed.map(\.identifier) == [first.identifier])
    }

    /// A journal file replaced by a shorter one (a new test root at the same path) is folded again from its start.
    @Test func shorterReplacementJournalIsFoldedFromItsStart() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "center").appending(path: "notification-center.jsonl")
        let presenter = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1]), label: "agent")
        try await presenter.add(try Self.message(1))
        try await presenter.add(try Self.message(2))
        _ = try await presenter.delivered()
        try FileManager.default.removeItem(at: file)
        let replacement = SharedNotificationCenter(file: file)
        try replacement.append(.add(try Self.message(3), build: BuildStamp(bytes: [1]), presenter: "app"))
        try replacement.setAuthorization(.denied)

        // Act
        let listed = try await presenter.delivered()
        let permission = await presenter.authorization()

        // Assert
        #expect(listed.map(\.identifier) == [try Self.message(3).identifier])
        #expect(permission == .denied)
    }

    /// The in-memory center lists what its journal folds to, after every kind of entry.
    @Test func memoryListingMatchesTheFoldOfTheJournal() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "agent")
        try await presenter.add(try Self.message(1))
        _ = try await presenter.delivered()
        try await presenter.add(try Self.message(2))
        try await presenter.add(try Self.message(3))
        try center.dismiss(try Self.message(2).identifier)
        try await presenter.add(try Self.message(1))
        try center.setAuthorization(.denied)

        // Act
        let listing = try center.listing()
        let state = try center.state()

        // Assert
        #expect(listing.delivered.map(\.identifier) == state.delivered.map(\.request.identifier))
        #expect(listing.delivered.map(\.identifier) == [try Self.message(1).identifier, try Self.message(3).identifier])
        #expect(listing.authorization == .denied)
    }
}
