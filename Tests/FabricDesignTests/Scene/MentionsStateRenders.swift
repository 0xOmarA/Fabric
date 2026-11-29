import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// C-7: the Mentions list (DESIGN.md 3.5.6) in the states no scene drew: no mentions at all ("No Mentions" in the rows'
/// place), its first read still pending after C38's 150 ms ("Loading mentions…"), its local read failed with Try Again,
/// the server's older mentions failed with the end line's retry, and, over undecryptable messages, the end line saying older
/// encrypted messages are still to be read here; each light and dark, the list hosted as the window hosts it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsStateRenders {
    /// The list's size in its pane.
    static let size = DesignSize(width: 360, height: 560)

    /// The four states of a signed-in account with nothing seeded. Each render's words are read from the list: the empty
    /// state alone, the loading line alone, the local failure's Try Again, the end line's failure. Mistake: a state drawn
    /// blank (the owner's report of 2026-11-22), or two states sharing one look.
    @Test func mentionsListRendersItsStatesInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "mentions-states")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let readers = session.surface.readers
            var outputs: [RenderOutput] = []
            var seen: [String: MentionsSeen] = [:]
            let held = HeldMentionReads(readers)
            let states: [(String, any SnapshotReading, OlderMentionsResult, @MainActor (MentionsListViewController) -> Bool)] = [
                ("mentions-empty", readers, .stored(OlderMentionsPage(reported: 0, added: 0, next: .end)), { $0.showsEmptyState }),
                ("mentions-failed", FailingMentionReads(), .notOwned, { $0.localReadRetry != nil }),
                ("mentions-older-failed", readers, .failed(.network(.serverUnavailable(status: 503))), { $0.endLine == L10n.mentionsOlderFailed() }),
                ("mentions-loading", held, .notOwned, { $0.loadingState != nil }),
            ]
            for (state, reader, older, shown) in states {
                let hosted = try await Self.host(reader: reader, older: older, in: scene, session: session)
                do {
                    try await scene.settle("\(state) shows") { hosted.laidOut(shown) }
                } catch {
                    Issue.record("\(state) never showed; the list said \(MentionsSeen(hosted.list)), \(held.held) reads held")
                    held.release()
                    throw error
                }
                seen[state] = MentionsSeen(hosted.list)
                outputs += try await Self.render(state, hosted, in: scene, into: folder)
                hosted.window.close()
            }
            held.release()
            return (outputs, seen)
        }

        // Assert
        let (outputs, seen) = run.value
        #expect(outputs.count == 8)
        #expect(seen["mentions-empty"].map { $0.empty && $0.loading == nil && !$0.retry } == true, "\(String(describing: seen["mentions-empty"]))")
        #expect(seen["mentions-loading"] == MentionsSeen(empty: false, loading: "Loading mentions…", retry: false, end: nil), "\(String(describing: seen["mentions-loading"]))")
        #expect(seen["mentions-failed"]?.retry == true && seen["mentions-failed"]?.empty == false, "\(String(describing: seen["mentions-failed"]))")
        #expect(seen["mentions-older-failed"]?.end == L10n.mentionsOlderFailed() && seen["mentions-older-failed"]?.empty == false,
            "\(String(describing: seen["mentions-older-failed"]))")
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// Row 15's conversation, whose encrypted messages this Mac cannot decrypt: once the server says it
    /// lists no older mentions, the end line says older encrypted messages are still to be read here, never "No Mentions"
    /// or the plain end. Mistake: the end line of a readable history on an account that cannot read its history.
    @Test func mentionsListSaysEncryptedHistoryIsStillToBeRead() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "mentions-history")

        // Act
        let run = try await DesignScene.run(seeding: [.row(.undecryptable)]) { scene, corpus in
            let session = corpus.session
            let hosted = try await Self.host(
                reader: session.surface.readers, older: .stored(OlderMentionsPage(reported: 0, added: 0, next: .end)), in: scene, session: session)
            try await scene.settle("the end line after the server's last page") {
                hosted.laidOut { $0.endLine != nil && $0.endLine != L10n.mentionsOlderNotLoaded() && $0.endLine != L10n.mentionsOlderLoading() }
            }
            let seen = MentionsSeen(hosted.list)
            let outputs = try await Self.render("mentions-history-unread", hosted, in: scene, into: folder)
            hosted.window.close()
            return (outputs, seen)
        }

        // Assert
        let (outputs, seen) = run.value
        #expect(outputs.count == 2)
        #expect(seen.end == L10n.mentionsOlderEncryptedUnread() && !seen.empty, "\(seen)")
    }

    /// A Mentions list over `reader`, its server's older mentions answered with `older`, hosted in a window of `size` on
    /// the scene's frames and clock (the scene lets the loading delay pass at rest, as a person waiting does).
    static func host(
        reader: any SnapshotReading, older: OlderMentionsResult, in scene: DesignScene, session: AccountSession
    ) async throws -> HostedMentions {
        let window = try #require(scene.composition.window)
        let surface = session.surface
        let list = MentionsListViewController(
            scheduler: window.scheduler, locale: Locale(identifier: "en_US"), clock: TimeSourceInstantClock(scene.time.timeSource)) { _ in }
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = list
        host.setContentSize(NSSize(width: size.width, height: size.height))
        host.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        let model = MentionsListModel(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), rooms: .every,
            reader: reader, feed: surface.feed, scheduler: window.scheduler,
            formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US")),
            older: AnsweredOlderMentions(result: older))
        await scene.operate("mentions.show") {
            list.show(model)
            host.contentView?.layoutSubtreeIfNeeded()
        }
        return HostedMentions(list: list, window: host)
    }

    /// `hosted` rendered light and dark as `state`.
    static func render(_ state: String, _ hosted: HostedMentions, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "mentions", state: state, appearance: appearance, size: size)
            outputs.append(try await scene.render(RenderRequest(key: key), of: hosted.window, into: folder))
        }
        return outputs
    }
}

/// A Mentions list and its window.
@MainActor
struct HostedMentions {
    /// The list.
    let list: MentionsListViewController
    /// Its window.
    let window: NSWindow

    /// Whether `holds` holds of the list once its window is laid out, as a shown window is before it draws: the table
    /// makes its end line's row, which asks the server for older mentions, only in a layout.
    func laidOut(_ holds: (MentionsListViewController) -> Bool) -> Bool {
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        return holds(list)
    }
}

/// What a Mentions list says.
struct MentionsSeen: Equatable, CustomStringConvertible {
    /// Whether "No Mentions" shows in the rows' place.
    let empty: Bool
    /// The loading line's words.
    let loading: String?
    /// Whether the local failure's Try Again shows.
    let retry: Bool
    /// The end line's words.
    let end: String?

    /// What `list` says now.
    @MainActor init(_ list: MentionsListViewController) {
        self.init(empty: list.showsEmptyState, loading: list.loadingState?.sentence.stringValue, retry: list.localReadRetry != nil, end: list.endLine)
    }

    /// These words.
    init(empty: Bool, loading: String?, retry: Bool, end: String?) {
        self.empty = empty
        self.loading = loading
        self.retry = retry
        self.end = end
    }

    /// The words, for a failed expectation.
    var description: String {
        "empty \(empty), loading \(loading ?? "none"), retry \(retry), end \(end ?? "none")"
    }
}

/// The server's older mentions, answered at once with one result.
private struct AnsweredOlderMentions: OlderMentionsRequesting {
    /// The answer.
    let result: OlderMentionsResult

    /// The answer, whatever the token.
    func olderMentions(from token: String?) async -> OlderMentionsResult {
        result
    }
}

/// Holds every read of the Mentions list on the scene's parked-exchange wait until the test releases them, then reads
/// through the store.
private final class HeldMentionReads: SnapshotReading {
    /// The real readers.
    private let reader: any SnapshotReading
    /// Whether the hold is over, and the reads waiting.
    private let state = Mutex<(released: Bool, waiting: [TrackedResumer<Void, Never>])>((false, []))

    /// A hold over `reader`.
    init(_ reader: any SnapshotReading) {
        self.reader = reader
    }

    /// How many reads wait now.
    var held: Int {
        state.withLock { $0.waiting.count }
    }

    /// Lets every waiting read, and every later one, through.
    func release() {
        let waiting = state.withLock { state in
            state.released = true
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        waiting.forEach { _ = $0.resume(returning: ()) }
    }

    /// Waits while the hold lasts, then reads through the store.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Versioned<Value> {
        await ExternalWait.wait(on: DesignWire.parkedExchange) { (resumer: TrackedResumer<Void, Never>) in
            let released = state.withLock { state in
                if !state.released {
                    state.waiting.append(resumer)
                }
                return state.released
            }
            if released {
                _ = resumer.resume(returning: ())
            }
        }
        return try await reader.read(body)
    }
}

/// Reads that always fail as a store that cannot read its file does.
private final class FailingMentionReads: SnapshotReading {
    /// Fails.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Versioned<Value> {
        throw .io(code: 5)
    }
}
