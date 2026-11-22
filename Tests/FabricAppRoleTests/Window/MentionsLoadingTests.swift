import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Mentions never shows a blank pane (the owner's report of 2026-11-22): while its first local read has not answered
/// it says "Loading mentions…", after C38's clear 150 ms, and the line goes when the read answers.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsLoadingTests {
    /// Fails if a pending first read leaves the list blank, if the line shows inside the first 150 ms, or if it stays
    /// after the read answered.
    @Test
    func aPendingFirstReadSaysMentionsAreLoading() async throws {
        // Arrange
        // The list's 150 ms are read on a clock of its own: the scene cannot rest while the test holds the read, so the
        // scene's clock, which moves only at rest, would never pass them.
        let listTime = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1)
        let reader = MentionsReadHold(open.session.surface.readers)
        let list = MentionsListViewController(
            scheduler: open.window.scheduler, locale: Locale(identifier: "en_US"), clock: TimeSourceInstantClock(listTime.timeSource)) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list

        // Act
        list.show(
            MentionsListModel(
                own: OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key), rooms: .every,
                reader: reader, feed: open.session.surface.feed, scheduler: open.window.scheduler,
                formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US")), older: HeldOlderMentions()))
        await open.scene.settle(untilAsync: { await reader.held > 0 })
        let early = list.loadingState
        await listTime.advance(by: .milliseconds(150))
        for _ in 0..<1_000 where list.loadingState == nil {
            await Task.yield()
        }
        let waiting = list.loadingState?.sentence.stringValue
        await reader.release()
        await open.scene.settle { list.loadingState == nil }
        let after = list.loadingState
        window.close()
        await open.close()

        // Assert
        #expect(early == nil)
        #expect(waiting == "Loading mentions…")
        #expect(after == nil)
    }
}

/// Holds every local read of the Mentions list until the test releases them, then reads through the store.
private actor MentionsReadHold: SnapshotReading {
    /// The real readers.
    private let reader: any SnapshotReading
    /// Whether reads still wait.
    private var holding = true
    /// The reads waiting for the release.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// A hold over `reader`.
    init(_ reader: any SnapshotReading) {
        self.reader = reader
    }

    /// How many reads wait now.
    var held: Int {
        waiting.count
    }

    /// Lets every waiting read, and every later one, through.
    func release() {
        holding = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Waits while the hold lasts, then reads through the store.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Versioned<Value> {
        if holding {
            await withCheckedContinuation { waiting.append($0) }
        }
        return try await reader.read(body)
    }
}
