import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// Settings › Sync drawn from an overview with every state, and the sidebar's sync line.
@MainActor
struct SyncPaneTests {
    /// The pane draws every group of an overview with two failed conversations, one in progress, one not started and
    /// one done, at the Settings measure, at the height the rows need; the picture goes to `FABRIC_SYNC_GALLERY` when it
    /// is set. The failed rows' "Failed" draws in the failure colour.
    @Test(arguments: DesignAppearance.allCases)
    func thePaneDrawsEveryGroup(appearance: DesignAppearance) throws {
        // Arrange
        let overview = try Self.overview(activity: .running)
        let rows = SyncOverviewRows(overview: overview) { _ in }.frame(width: 496, alignment: .leading)
            .environment(\.fabricContrast, ContrastSetting(appearance))
        let host = NSHostingView(rootView: rows)
        let size = CGSize(width: 496, height: host.fittingSize.height)
        let probe = LabelProbe(appearance: appearance, size: size)
        defer { probe.close() }
        host.frame = probe.sheet.bounds
        probe.sheet.addSubview(host)

        // Act
        let bitmap = try GalleryRenderer.bitmap(of: probe.laidOut())
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SYNC_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: "sync-pane-\(appearance.rawValue).png"))
        }
        let grid = try PixelGrid(bitmap)
        let failure = FabricColor.resolved(.fixed(.failure), in: appearance)
        let failureInk = (0..<grid.height).contains { y in (grid.width * 3 / 4..<grid.width).contains { x in grid[x: x, y: y].deltaE(to: failure) < 12 } }

        // Assert
        #expect(size.height > 300 && size.height < 560, "height \(size.height)")
        #expect(failureInk)
    }

    /// The words: the overall line counts the conversations and the share, a paused sync says why, an in-progress row
    /// says what is on this Mac and about what is left, a failed one why it failed.
    @Test func theWordsSayWhatIsLeftAndWhy() throws {
        // Arrange
        let running = try Self.overview(activity: .running)
        let paused = try Self.overview(activity: .paused(.offline))
        let row = try #require(running.conversations.first { $0.name == "Design reviews" })

        // Act
        let overall = SyncPageCopy.overall(running)
        let pausedLine = SyncPageCopy.overall(paused)

        // Assert
        #expect(overall == "Downloading message history: 28% · 1 of 5 conversations complete.")
        #expect(pausedLine == "Paused: no connection to the server. 28% downloaded · 1 of 5 conversations complete. Fabric continues when the connection is back.")
        #expect(SyncPageCopy.status(row) == "42%")
        #expect(SyncPageCopy.detail(row) == "1,200 messages on this Mac, about 1,650 left.")
        #expect(SyncPageCopy.failure(.connection) == "Fabric couldn't reach the server.")
        #expect(SyncPageCopy.group(.failed, count: 2) == "Failed (2)")
        #expect(SyncPageCopy.overall(SyncPageOverview(activity: .off, conversations: [])) == "This copy of Fabric doesn't download history.")
        #expect(SyncPageCopy.overall(try Self.finished()) == "All your history is on this Mac: 68 conversations, 13,600 messages.")
    }

    /// The sidebar shows "Syncing history 42%" as one link to Settings › Sync, pinned against the fold, while the sync runs,
    /// "paused" while it waits, and nothing once every conversation is done or in a copy whose sync is off.
    @Test func theSidebarLineShowsOnlyWhileConversationsAreLeft() throws {
        // Arrange
        let running = try Self.overview(activity: .running)
        let paused = try Self.overview(activity: .paused(.offline))
        let done = SyncPageOverview(
            activity: .complete,
            conversations: [SyncPageConversation(room: try RoomId("!d:example.org"), name: "Done", messagesOnDevice: 4, estimatedRemaining: nil, state: .done)])

        // Act
        let line = HealthLine.historySync(running)
        let pausedLine = HealthLine.historySync(paused)

        // Assert
        #expect(line?.text == "Syncing history \(running.percent)%")
        #expect(line?.button?.title == line?.text && line?.linkOnly == true)
        #expect(line?.pinned == true)
        #expect(line?.button?.action == .fix(.showSettings(.sync)))
        #expect(pausedLine?.text == "History sync paused \(paused.percent)%")
        #expect(HealthLine.historySync(done) == nil)
        #expect(HealthLine.historySync(SyncPageOverview(activity: .off, conversations: [])) == nil)
        #expect(HealthLine.historySync(nil) == nil)
    }

    /// A finished page is its summary and a fold: 68 complete conversations draw one line and the disclosure, never 68
    /// rows of the same word (A127); opened, the fold lists them. Fails if the complete rows showed unasked.
    @Test func aFinishedPageFoldsItsCompleteConversations() throws {
        // Arrange
        let finished = try Self.finished()
        let folded = NSHostingView(rootView: SyncOverviewRows(overview: finished) { _ in }.frame(width: 496, alignment: .leading))
        let open = NSHostingView(rootView: SyncOverviewRows(overview: finished, retry: { _ in }, showsComplete: true).frame(width: 496, alignment: .leading))

        // Act
        let foldedHeight = folded.fittingSize.height
        let openHeight = open.fittingSize.height

        // Assert
        #expect(foldedHeight < 90, "folded \(foldedHeight)")
        #expect(openHeight > 68 * 20, "open \(openHeight)")
        #expect(SyncPageCopy.showComplete(68) == "Show complete conversations (68)")
    }

    /// 68 complete conversations of 200 messages each.
    static func finished() throws -> SyncPageOverview {
        SyncPageOverview(
            activity: .complete,
            conversations: try (1...68).map { index in
                SyncPageConversation(
                    room: try RoomId("!room\(index):example.org"), name: "Archive \(index)", messagesOnDevice: 200, estimatedRemaining: 0, state: .done)
            })
    }

    /// An overview with two failed conversations, one in progress at 42%, one not started and one done.
    static func overview(activity: SyncPageActivity) throws -> SyncPageOverview {
        SyncPageOverview(
            activity: activity,
            conversations: [
                SyncPageConversation(room: try RoomId("!a:example.org"), name: "Design reviews", messagesOnDevice: 1_200, estimatedRemaining: 1_650,
                                     state: .inProgress(fraction: 0.42)),
                SyncPageConversation(room: try RoomId("!b:example.org"), name: "Ava Chen", messagesOnDevice: 20, estimatedRemaining: nil, state: .notStarted),
                SyncPageConversation(room: try RoomId("!c:example.org"), name: "Release planning", messagesOnDevice: 80, estimatedRemaining: nil,
                                     state: .failed(.connection)),
                SyncPageConversation(room: try RoomId("!d:example.org"), name: "Announcements", messagesOnDevice: 400, estimatedRemaining: nil, state: .done),
                SyncPageConversation(room: try RoomId("!e:example.org"), name: "Old archive", messagesOnDevice: 20, estimatedRemaining: nil,
                                     state: .failed(.refused)),
            ])
    }
}
