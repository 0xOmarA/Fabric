import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The shared notification center's listing (PN 4.4; backbone 9.1, BB-A22): the delivered list and the permission
/// its presenters read on every pass are folded incrementally from the journal file, so they equal the full fold of
/// `state()` whichever process appended, and a long journal is never re-read whole on each pass.
@Suite(.serialized, .scratchDirectory)
struct CenterListingTests {
    /// The build both presenters add as.
    static let build = BuildStamp(bytes: [1])

    /// The request of event `event`.
    static func request(_ event: Int64) throws -> PresenterRequest {
        let identifier = try NotificationIdentifier.ledger(
            account: try AccountKey("0123456789abcdef0123456789abcdef"), storeTag: try StoreTag("a1b2c3d4"),
            subject: .event(room: try RoomNid(1), event: try EventNid(event)))
        return PresenterRequest(
            identifier: identifier, threadIdentifier: "thread", category: .message,
            content: RenderedNotificationText(title: "Bob", subtitle: nil, body: "message \(event) with a body of ordinary length"), sound: .none,
            interruption: .passive, activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .plain)
    }

    /// One center adds, removes, re-adds and changes the permission while another center over the same file lists
    /// between the steps: each listing equals the full fold, a re-add after a removal is listed once, and a journal
    /// replaced by a shorter file is folded again from its start.
    @Test func listingFollowsTheJournalAcrossCentersAndAReplacedFile() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "center").appending(path: "notification-center.jsonl")
        let writer = SharedNotificationCenter(file: file)
        let reader = SharedNotificationCenter(file: file)
        let replacement = SharedNotificationCenter(file: file)
        let first = try Self.request(1)
        let second = try Self.request(2)
        let third = try Self.request(3)

        // Act
        try writer.append(.add(first, build: Self.build, presenter: "app"))
        try writer.append(.add(second, build: Self.build, presenter: "app"))
        let afterAdds = try reader.listing()
        try writer.append(.remove([first.identifier], presenter: "app"))
        try writer.dismiss(second.identifier)
        try writer.append(.add(first, build: Self.build, presenter: "agent"))
        try writer.setAuthorization(.denied)
        let afterChanges = try reader.listing()
        let fullFold = try reader.state()
        try FileManager.default.removeItem(at: file)
        try replacement.append(.add(third, build: Self.build, presenter: "app"))
        let afterReplacement = try reader.listing()

        // Assert
        #expect(afterAdds.delivered.map(\.identifier) == [first.identifier, second.identifier])
        #expect(afterAdds.authorization == .authorized)
        #expect(afterChanges.delivered.map(\.identifier) == [first.identifier])
        #expect(afterChanges.authorization == .denied)
        #expect(Set(fullFold.delivered.map(\.request.identifier)) == Set(afterChanges.delivered.map(\.identifier)))
        #expect(afterReplacement.delivered.map(\.identifier) == [third.identifier])
        #expect(afterReplacement.authorization == .authorized)
    }

    /// A presenter over a journal of 20,000 adds lists it 20 times (with the permission each time): the child's
    /// footprint peak grows by less than 40 MB (about 21 MB measured in a debug build: the fold of 20,000 identifiers,
    /// the listings it returns and one chunk of the file), where folding the whole journal on every call grew it by
    /// about 300 MB. Measured in an exit-test child, because the other suites of the target share this process.
    @Test(.timeLimit(.minutes(5)))
    func presenterListsALongJournalWithinBoundedMemory() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "long-center").appending(path: "notification-center.jsonl")
        let center = SharedNotificationCenter(file: file)
        for event in 1...20_000 {
            try center.append(.add(try Self.request(Int64(event)), build: Self.build, presenter: "app"))
        }
        let path = file.path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [path = path as String] in
            let presenter = RecordingPresenter(
                center: SharedNotificationCenter(file: URL(filePath: path)), build: BuildStamp(bytes: [1]), label: "agent")
            let before = try ListingFootprint.read()
            var listed = 0
            for _ in 0..<20 {
                listed = try await presenter.delivered().count
                _ = await presenter.authorization()
            }
            let after = try ListingFootprint.read()
            print("\(ListingFootprint.marker)\(after.peak - before.current) \(listed)")
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(ListingFootprint.marker) })
        let values = line.dropFirst(ListingFootprint.marker.count).split(separator: " ").compactMap { Int64($0) }

        // Assert
        #expect(values.count == 2)
        #expect(values.last == 20_000)
        #expect((values.first ?? .max) < 40_000_000, "footprint peak grew by \(values.first ?? -1) bytes")
    }
}

/// This process's physical footprint and its peak, read with the system `footprint` tool.
struct ListingFootprint {
    /// The prefix of the child's report line.
    static let marker = "center-listing-footprint="

    /// The current footprint in bytes.
    let current: Int64
    /// The largest footprint so far in bytes.
    let peak: Int64

    /// Reads both values now.
    static func read() throws -> ListingFootprint {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier), "-f", "bytes"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard let current = value(after: "phys_footprint: ", in: output), let peak = value(after: "phys_footprint_peak: ", in: output) else {
            throw ListingFootprintError.unreadable(output)
        }
        return ListingFootprint(current: current, peak: peak)
    }

    /// The number of bytes after `label` in `output`.
    private static func value(after label: String, in output: String) -> Int64? {
        guard let range = output.range(of: label) else {
            return nil
        }
        return Int64(output[range.upperBound...].prefix { $0.isNumber })
    }
}

/// Why the footprint could not be read.
enum ListingFootprintError: Error {
    /// The tool's output held no footprint values.
    case unreadable(String)
}
