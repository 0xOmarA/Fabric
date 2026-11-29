import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Observation
import Synchronization
import Testing

/// The room preview page in the states no picture showed (C-102): the summary on its way, a room that is not
/// world-readable, a peek that found no messages, a peek that failed, a room the account is banned from, a summary
/// that could not be read, a Join refused for an account limit with and without the server's page (C-306), and a Join
/// on its way; light and dark, each sidecar reading the page's words.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPreviewRenders {
    /// The room every state previews.
    private static let room = try! RoomId("!lounge:example.org")

    /// Every state draws its own words, and a state that has none of a neighbour's words does not show them.
    @Test func previewStatesRenderInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "room-preview")
        let states = Self.states
        var words: [String: [String]] = [:]
        var joins: [String: Bool] = [:]

        // Act
        for appearance in RenderSet.a.appearances {
            for state in states {
                let source = StatePreviews(summary: state.summary, peek: state.peek)
                let model = RoomPreviewModel(source: source, time: ManualTimeSource().timeSource)
                let offers = RoomPreviewOffers(mayJoin: true, mayKnock: true)
                let page = RoomPreviewPageController(model: model, photos: nil, offers: offers)
                page.resolveOffer = { preview in offers.offer(for: preview.action) }
                page.join = { _ in }
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.contentViewController = page
                window.setContentSize(NSSize(width: 640, height: 480))
                model.open(.room(Self.room), via: [])
                if state.name != "loading" {
                    await Self.until { state.settled(model.state) }
                }
                if let attempt = state.attempt {
                    page.show(attempt)
                }
                window.layoutIfNeeded()
                page.view.layoutSubtreeIfNeeded()
                let key = try RenderKey(surface: "c-room-preview", state: state.name, appearance: appearance, contrast: .standard,
                                        size: DesignSize(width: 640, height: 480))
                let render = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                words[state.name, default: []] = RenderedText.texts(in: render.sidecar) + render.sidecar.views.compactMap { $0.accessibility?.label }
                joins[state.name] = !page.actionButton.isHiddenOrHasHiddenAncestor && page.actionButton.isDescendant(of: page.view)
                model.close()
            }
        }

        // Assert
        for state in states {
            let shown = words[state.name] ?? []
            for line in state.shows {
                #expect(RenderedText.contains(line, in: shown), "\(state.name) does not show “\(line)”: \(shown)")
            }
            for line in state.hides {
                #expect(!RenderedText.contains(line, in: shown), "\(state.name) shows “\(line)”")
            }
            #expect(joins[state.name] == state.offersJoin, "\(state.name): Join shown \(String(describing: joins[state.name]))")
        }
    }

    /// One state of the page: what its source answers, when it has settled, and which words it shows and must not show.
    struct State {
        let name: String
        let summary: Result<RoomPreviewSummary, NetworkFailure>?
        let peek: Result<RoomPeek, NetworkFailure>?
        let settled: @MainActor (RoomPreviewState) -> Bool
        let shows: [String]
        let hides: [String]
        let offersJoin: Bool
        /// The Join the page shows as pressed and answered, where the state has one.
        var attempt: RoomPreviewJoinAttempt? = nil
    }

    /// The nine states.
    static var states: [State] {
        let closed = summary(worldReadable: false)
        let open = summary(worldReadable: true)
        let banned = summary(worldReadable: false, membership: .banned)
        let shown: @MainActor (RoomPreviewState) -> Bool = { state in
            guard case .showing(let preview) = state else { return false }
            if case .peeking = preview.content { return false }
            return true
        }
        let failed: @MainActor (RoomPreviewState) -> Bool = { state in
            if case .failed = state { true } else { false }
        }
        let peekLines = [L10n.roomPreviewNoMessages(), L10n.roomPreviewMessagesUnavailable()]
        return [
            State(name: "loading", summary: nil, peek: nil, settled: { _ in true }, shows: [], hides: peekLines, offersJoin: false),
            State(name: "not-world-readable", summary: .success(closed), peek: nil, settled: shown,
                  shows: [L10n.roomPreviewJoinToSee()], hides: peekLines, offersJoin: true),
            State(name: "peek-empty", summary: .success(open), peek: .success(RoomPeek(events: [], state: [], end: nil)), settled: shown,
                  shows: [L10n.roomPreviewNoMessages()], hides: [L10n.roomPreviewMessagesUnavailable(), L10n.roomPreviewJoinToSee()], offersJoin: true),
            State(name: "peek-failed", summary: .success(open), peek: .failure(.rejected(.forbidden, status: 403)), settled: shown,
                  shows: [L10n.roomPreviewMessagesUnavailable()], hides: [L10n.roomPreviewNoMessages()], offersJoin: true),
            State(name: "banned", summary: .success(banned), peek: nil, settled: shown, shows: [FormsCopy.banned], hides: peekLines, offersJoin: false),
            State(name: "summary-failed", summary: .failure(.rejected(.notFound, status: 404)), peek: nil, settled: failed,
                  shows: [], hides: peekLines, offersJoin: false),
            // The same account limit refusing the Join, at the place it was pressed, with then without the server's
            // page about it (C-306): Learn More beside the line only when the server sent one, and no Try Again in either:
            // the action button stays hidden (`offersJoin`), though its hidden title may read "Try Again".
            State(name: "join-refused-limit-learn-more", summary: .success(closed), peek: nil, settled: shown,
                  shows: [limitLine, FormsCopy.learnMore], hides: [], offersJoin: false,
                  attempt: .refused(limitRefusal(page: "https://example.org/plans"), server: "example.org")),
            State(name: "join-refused-limit", summary: .success(closed), peek: nil, settled: shown,
                  shows: [limitLine], hides: [FormsCopy.learnMore], offersJoin: false,
                  attempt: .refused(limitRefusal(page: nil), server: "example.org")),
            // A Join on its way (C-102): the spinner and "Joining…" where the attempt's line goes, the Join itself
            // disabled, and no refusal's words.
            State(name: "joining", summary: .success(closed), peek: nil, settled: shown,
                  shows: [L10n.timelineWaitingJoin()], hides: [limitLine, FormsCopy.tryAgain], offersJoin: true, attempt: .joining),
        ]
    }

    /// The line an account limit that can be raised says, naming the account's server.
    static let limitLine = "You've reached a limit on example.org. This limit can be raised."

    /// A join refused for an account limit that can be raised, with the server's page about it when `page` is given.
    static func limitRefusal(page: String?) -> JoinRefusal {
        JoinRefusal(
            intent: .random(), reason: .rejected(try! ErrorCode("M_USER_LIMIT_EXCEEDED")), guest: .notGuestSpecific,
            limit: RefusalLimit(raisable: true, info: page))
    }

    /// A summary of the room, world-readable or not, with the account's membership when it has one.
    static func summary(worldReadable: Bool, membership: RoomPreviewMembership? = nil) -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: room, name: UserText("Lounge"), topic: UserText("Where the team talks about everything else."), alias: nil, joinedMembers: 12,
            worldReadable: worldReadable, guestsCanJoin: false, avatar: nil, joinRule: .public, allowedRooms: [], roomType: nil, roomVersion: "11",
            membership: membership)
    }

    /// Suspends until `done` holds, woken by the model's observation callbacks of what `done` reads.
    static func until(_ done: @escaping @MainActor () -> Bool) async {
        while !done(), !Task.isCancelled {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = done()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

/// A preview source that answers one summary and one peek; a summary it has none for never comes (the loading state).
private final class StatePreviews: RoomPreviewing {
    /// The answers.
    private let answers: Mutex<(summary: Result<RoomPreviewSummary, NetworkFailure>?, peek: Result<RoomPeek, NetworkFailure>?)>

    /// A stream that never yields: a follow waits on it until the preview's task is cancelled.
    private let quiet: AsyncStream<Void>
    /// Keeps `quiet` open.
    private let keepsQuiet: AsyncStream<Void>.Continuation

    init(summary: Result<RoomPreviewSummary, NetworkFailure>?, peek: Result<RoomPeek, NetworkFailure>?) {
        answers = Mutex((summary, peek))
        (quiet, keepsQuiet) = AsyncStream<Void>.makeStream()
    }

    func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary {
        guard let answer = answers.withLock({ $0.summary }) else {
            throw .rejected(.notFound, status: 404)
        }
        return try answer.get()
    }

    func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek {
        try (answers.withLock { $0.peek } ?? .success(RoomPeek(events: [], state: [], end: nil))).get()
    }

    /// Nothing new arrives while the picture is taken; the wait ends when the preview closes.
    func peekNext(_ room: RoomId, from token: String) async throws(NetworkFailure) -> RoomPeek {
        for await _ in quiet {}
        throw .rejected(.notFound, status: 404)
    }
}
