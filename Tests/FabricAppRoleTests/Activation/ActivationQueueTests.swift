import FabricAPI
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The UI role's activation queue (PN 1.8.7 step 4, ES 1.8.2, DESKTOP-10): destinations wait for the window, request
/// rows of a real `agent.sqlite` are consumed by position alone, a recreated file resets the position.
@MainActor
@Suite(.scratchDirectory)
struct ActivationQueueTests {
    /// If two message notifications are clicked in quick succession, a slow first lookup cannot replace the second.
    @Test func slowNotificationLookupCannotReplaceTheNewerClick() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let old = try Self.url(room: 1, event: 10)
        let new = try Self.url(room: 2, event: 20)
        let gate = HeldGate()
        let started = AsyncStream<Void>.makeStream()
        let resolver = DelayedActivationResolver(held: old, gate: gate, started: started.continuation)
        await queue.windowReady(ActivationServices(navigator: window, requests: try await Rows(), resolver: resolver, activator: RecordedActivations()))

        // Act
        let first = Task { await queue.navigate(to: .url(old)) }
        var entries = started.stream.makeAsyncIterator()
        _ = await entries.next()
        await queue.navigate(to: .url(new))
        gate.release()
        await first.value

        // Assert
        #expect(window.destinations == [Self.event(room: 2, event: 20)])
    }

    /// A click that arrives before the window is ready (F-PN5: it can arrive before `applicationDidFinishLaunching`) is
    /// queued and opened right after the first frame; of several, the newest destination opens, once.
    @Test func destinationsBeforeWindowReadyOpenTheNewestOnceAfterTheFirstFrame() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let rows = try await Rows()
        await queue.navigate(to: .url(try Self.url(room: 1, event: 10)))
        await queue.navigate(to: .url(try Self.url(room: 2, event: 20)))
        let openedBeforeReady = window.destinations.count

        // Act
        await queue.windowReady(Self.services(window, rows: rows))

        // Assert
        #expect(openedBeforeReady == 0)
        #expect(queue.statistics.queued == 2)
        #expect(window.destinations == [Self.event(room: 2, event: 20)])
    }

    /// At window-ready the newest request row opens and becomes the consumed position; a later check finds nothing
    /// newer and opens nothing; a row appended afterwards opens at the next check.
    @Test func requestRowsAreConsumedByPositionAndOpenedOnce() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let rows = try await Rows()
        try await rows.append(try Self.url(room: 1, event: 10))

        // Act
        await queue.windowReady(Self.services(window, rows: rows))
        await queue.checkRequests()
        let afterRepeat = window.destinations
        let appended = try await rows.append(try Self.url(room: 2, event: 20))
        await queue.checkRequests()
        let file = try await rows.fileIdentity()

        // Assert
        #expect(afterRepeat == [Self.event(room: 1, event: 10)])
        #expect(window.destinations == [Self.event(room: 1, event: 10), Self.event(room: 2, event: 20)])
        #expect(queue.position == .consumed(file: file, seq: appended))
    }

    /// A recreated `agent.sqlite` has a new file identity: its first row (sequence 1, below the consumed 7) is new to
    /// the UI and opens, rather than being skipped as already consumed.
    @Test func recreatedAgentFileResetsTheConsumedPosition() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let rows = try await Rows()
        for event in 1...7 {
            try await rows.append(try Self.url(room: 1, event: Int64(event)))
        }
        await queue.windowReady(Self.services(window, rows: rows))
        let consumedBefore = queue.position
        let fileBefore = try await rows.fileIdentity()

        // Act
        try await rows.recreate()
        let first = try await rows.append(try Self.url(room: 3, event: 30))
        await queue.checkRequests()
        let file = try await rows.fileIdentity()

        // Assert
        #expect(first == ActivationSequence(value: 1))
        #expect(file != fileBefore)
        #expect(consumedBefore == .consumed(file: fileBefore, seq: ActivationSequence(value: 7)))
        #expect(window.destinations == [Self.event(room: 1, event: 7), Self.event(room: 3, event: 30)])
        #expect(queue.position == .consumed(file: file, seq: first))
    }

    /// Of several unread rows only the newest opens (PN 1.8.7 step 4), and the app is brought forward once per opening.
    @Test func severalNewRowsOpenOnlyTheNewestAndActivateOnce() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let rows = try await Rows()
        try await rows.append(try Self.url(room: 1, event: 10))
        try await rows.append(try Self.url(room: 2, event: 20))
        let activator = RecordedActivations()

        // Act
        await queue.windowReady(ActivationServices(navigator: window, requests: rows, resolver: DirectResolver(), activator: activator))

        // Assert
        #expect(window.destinations == [Self.event(room: 2, event: 20)])
        #expect(activator.count == 1)
    }

    /// A malformed `x-fabric-open:` URL is refused by the codec and brings the window forward as it was; other schemes
    /// are not the queue's.
    @Test func malformedActivationURLOpensTheLastState() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        await queue.windowReady(Self.services(window, rows: try await Rows()))

        // Act
        await queue.open(urls: ["x-fabric-open://n?v=1&k=event&a=nothex", "https://example.org/x-fabric-open"])

        // Assert
        #expect(queue.statistics.refusedURLs == 1)
        #expect(window.lastStates == 1)
        #expect(window.destinations.isEmpty)
    }

    /// `matrix:` URIs opened from outside Fabric open in the account the window shows, with their `via` and action: a
    /// room alias, a room ID with `via` and `action=join`, an event, a user's profile and a user with `action=chat`; one
    /// that arrives before the window is ready waits for it like any other destination.
    @Test func externalMatrixUriOpensTheDestination() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        let rows = try await Rows()
        await queue.open(urls: ["matrix:r/plans:a.example"])
        let openedBeforeReady = window.destinations.count
        await queue.windowReady(Self.services(window, rows: rows))
        let room = try RoomId("!r:a.example")
        let via = [try ServerName("b.example")]
        let alice = try UserId("@alice:a.example")

        // Act
        for url in [
            "matrix:roomid/r:a.example?via=b.example&action=join", "MATRIX:roomid/r:a.example/e/ev?via=b.example", "matrix:u/alice:a.example",
            "matrix:u/alice:a.example?action=chat",
        ] {
            await queue.open(urls: [url])
        }

        // Assert
        #expect(window.steps.allSatisfy { if case .navigated = $0 { false } else { true } }, "every link went the outside way")
        #expect(openedBeforeReady == 0)
        #expect(
            window.destinations == [
                .link(Self.account, RoomLink(room: .alias(try RoomAlias("#plans:a.example")), event: nil, via: [], intent: .open)),
                .link(Self.account, RoomLink(room: .room(room), event: nil, via: via, intent: .join)),
                .link(Self.account, RoomLink(room: .room(room), event: try EventId("$ev"), via: via, intent: .open)),
                .user(Self.account, alice), .chat(Self.account, alice),
            ])
        #expect(queue.statistics.refusedURLs == 0)
    }

    /// A matrix.to link (the form people send, with `via`) handed to the queue's one entry opens as the same link as a
    /// `matrix:` URI does: a link to a message lands on that message, a link to a conversation and to a person open
    /// them; a matrix.to link that names nothing is said on the window, and an ordinary web address is not the queue's.
    @Test func aMatrixToLinkOpensAsAMatrixUriDoes() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        await queue.windowReady(Self.services(window, rows: try await Rows()))
        let room = try RoomId("!plans:example.org")
        let via = [try ServerName("example.org")]

        // Act
        for url in [
            "https://matrix.to/#/!plans:example.org/$launch?via=example.org", "https://matrix.to/#/!plans:example.org?via=example.org",
            " https://matrix.to/#/@alice:example.org ", "https://matrix.to/#/nothing", "https://example.org/page",
        ] {
            await queue.open(urls: [url])
        }

        // Assert
        #expect(
            window.destinations == [
                .link(Self.account, RoomLink(room: .room(room), event: try EventId("$launch"), via: via, intent: .open)),
                .link(Self.account, RoomLink(room: .room(room), event: nil, via: via, intent: .open)),
                .user(Self.account, try UserId("@alice:example.org")),
            ])
        #expect(window.refusals == [.unreadable])
        #expect(queue.statistics.refusedURLs == 1)
    }

    /// A text a person handed Fabric as a link (the Service, a drop on the Dock icon) opens when it is a `matrix:` URI
    /// or a matrix.to link, as one opened from another app does; anything else (plain words, a web address, an
    /// `x-fabric-open:` URL, a sign-in callback, empty text, a megabyte that begins as a link) is refused and said on
    /// the window, each once. Fails if such a text is ignored without a word, or if an `x-fabric-open:` URL or a
    /// callback handed over this way opens anything.
    @Test func aTextHandedOverAsALinkOpensOrIsSaidOnTheWindow() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        await queue.windowReady(Self.services(window, rows: try await Rows()))
        let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"
        let others = [
            "hello", "https://example.org/page", try Self.url(room: 1, event: 10).text, "app.fabric.mac.dev://callback?code=1", "",
            message + "&pad=" + String(repeating: "a", count: 1 << 20),
        ]

        // Act
        await queue.open(linkText: message)
        await queue.open(linkText: "matrix:u/alice:example.org")
        for text in others {
            await queue.open(linkText: text)
        }

        // Assert
        #expect(
            window.destinations == [
                .link(
                    Self.account,
                    RoomLink(room: .room(try RoomId("!plans:example.org")), event: try EventId("$launch"), via: [try ServerName("example.org")], intent: .open)),
                .user(Self.account, try UserId("@alice:example.org")),
            ])
        #expect(window.refusals == Array(repeating: .unreadable, count: others.count))
        #expect(queue.statistics.refusedURLs == others.count)
    }

    /// A burst whose texts Fabric cannot open, an over-long one among them, says one notice with the count of all of them
    /// and brings the app forward once. Fails if the over-long text is said alone or left out of the count.
    @Test func anOverLongTextInABurstCountsInItsOneNotice() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        let activations = RecordedActivations()
        await queue.windowReady(ActivationServices(navigator: window, requests: try await Rows(), resolver: DirectResolver(), activator: activations))
        let long = "matrix:u/" + String(repeating: "a", count: 1 << 20)

        // Act
        await queue.open(urls: ["matrix:x/one", long, "matrix:x/two"])
        await queue.open(urls: ["matrix:x/three", long])

        // Assert
        #expect(window.refusals == [.unreadableLinks(3), .unreadableLinks(2)])
        #expect(activations.count == 2)
        #expect(window.destinations.isEmpty)
    }

    /// A link handed over with no account signed in is refused and the window says to sign in; one handed over before the
    /// window is ready waits and opens right after the first frame. Fails if the link opens with no account, is lost
    /// without a word, or opens before the window is ready.
    @Test func aHandedLinkWaitsForTheWindowAndNeedsAnAccount() async throws {
        // Arrange
        let early = ActivationQueue()
        let earlyWindow = RecordingNavigator()
        earlyWindow.shownAccount = Self.account
        let signedOut = ActivationQueue()
        let signedOutWindow = RecordingNavigator()
        await signedOut.windowReady(Self.services(signedOutWindow, rows: try await Rows()))

        // Act
        await early.open(linkText: "matrix:u/alice:example.org")
        let beforeReady = earlyWindow.destinations
        await early.windowReady(Self.services(earlyWindow, rows: try await Rows()))
        await signedOut.open(linkText: "matrix:u/alice:example.org")

        // Assert
        #expect(beforeReady.isEmpty)
        #expect(earlyWindow.destinations == [.user(Self.account, try UserId("@alice:example.org"))])
        #expect(signedOutWindow.destinations.isEmpty)
        #expect(signedOutWindow.refusals == [.noAccount])
    }

    /// A megabyte of text handed to the queue's one entry (a Service, a drop, another app) is refused as an unreadable
    /// link, even when it begins as a link to a message the link parser would read, and counts as one more link of its
    /// burst: a burst whose newest is a link of the longest length opens that link and drops the rest unread; a burst
    /// whose newest is the megabyte says it on the window. Fails if the queue reads the text without its length cap,
    /// refuses a link of the longest length, or opens the megabyte.
    @Test func aMegabyteOfTextIsRefusedAsAnUnreadableLink() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        await queue.windowReady(Self.services(window, rows: try await Rows()))
        let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"
        let huge = message + "&pad=" + String(repeating: "a", count: 1 << 20)
        let longest = message + "&pad=" + String(repeating: "a", count: PastedLink.maximumLength - message.utf8.count - 5)
        #expect(MatrixLink.parse(huge) != nil)

        // Act
        await queue.open(urls: [huge, "matrix:" + String(repeating: "r", count: 1 << 20), longest])
        await queue.open(urls: [longest, huge])

        // Assert
        #expect(window.refusals == [.unreadable])
        #expect(
            window.destinations == [
                .link(
                    Self.account,
                    RoomLink(room: .room(try RoomId("!plans:example.org")), event: try EventId("$launch"), via: [try ServerName("example.org")], intent: .open))
            ])
        #expect(queue.statistics.refusedURLs == 3)
    }

    /// A `matrix:` URL that names nothing Fabric opens, or arrives while no account is shown, is counted as refused and
    /// opens nothing, rather than being dropped silently.
    @Test func malformedOrAccountlessMatrixUriIsCountedAsRefused() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        await queue.windowReady(Self.services(window, rows: try await Rows()))

        // Act
        await queue.open(urls: ["matrix:x/thing", "matrix:u/", "matrix:r/plans:a.example"])

        // Assert
        #expect(queue.statistics.refusedURLs == 3)
        #expect(queue.statistics.opened == 0)
        #expect(window.destinations.isEmpty)
    }

    /// No press of a `matrix:` link ends without a word, and a burst says one: the newest of a burst that arrives while
    /// no account is shown brings the window forward saying there is no account, and brings the app forward once; a
    /// burst whose newest Fabric cannot read says once how many it could not read.
    @Test func aMatrixUriThatOpensNothingIsSaidOnTheWindow() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        let activations = RecordedActivations()
        await queue.windowReady(ActivationServices(navigator: window, requests: try await Rows(), resolver: DirectResolver(), activator: activations))

        // Act
        await queue.open(urls: ["matrix:x/thing", "matrix:u/", "matrix:r/plans:a.example", "matrix:roomid/r:a.example/e/ev"])
        let afterAccountless = (window.refusals, activations.count)
        await queue.open(urls: ["matrix:x/one", "matrix:r/plans:a.example", "matrix:x/two", "matrix:x/three"])

        // Assert
        #expect(afterAccountless.0 == [.noAccount])
        #expect(afterAccountless.1 == 1)
        #expect(window.refusals == [.noAccount, .unreadableLinks(3)])
        #expect(activations.count == 2)
        #expect(window.destinations.isEmpty)
        #expect(queue.statistics.droppedLinks == 6)
    }

    /// A burst of links from another app collapses to its newest (one link at a time): only the newest reaches the
    /// window, the earlier ones dropped unread, whatever they were; the window and the app come forward once for it.
    @Test func aBurstOfLinksCollapsesToItsNewest() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        let activations = RecordedActivations()
        await queue.windowReady(ActivationServices(navigator: window, requests: try await Rows(), resolver: DirectResolver(), activator: activations))
        let newest = RoomLink(room: .alias(try RoomAlias("#a4:watcher.example")), event: nil, via: [], intent: .open)

        // Act
        await queue.open(urls: ["matrix:r/a1:watcher.example", "matrix:r/a2:watcher.example", "matrix:x/bad", "matrix:r/a4:watcher.example"])

        // Assert
        #expect(window.steps == [.broughtForward(.link(Self.account, newest)), .navigatedFromOutside(.link(Self.account, newest))])
        #expect(window.refusals.isEmpty)
        #expect(activations.count == 1)
        #expect(queue.statistics.droppedLinks == 3)
    }

    /// A link that arrives while an older link's question or notice shows replaces it where the person already is: the
    /// window navigates, but neither it nor the app is brought forward again, and a refusal over it neither.
    @Test func aNewerLinkOverAnOlderLinksSheetIsNotBroughtForwardAgain() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        let activations = RecordedActivations()
        await queue.windowReady(ActivationServices(navigator: window, requests: try await Rows(), resolver: DirectResolver(), activator: activations))
        await queue.open(urls: ["matrix:r/a1:watcher.example"])
        window.showsLinkSheet = true
        let second = RoomLink(room: .alias(try RoomAlias("#a2:watcher.example")), event: nil, via: [], intent: .open)

        // Act
        await queue.open(urls: ["matrix:r/a2:watcher.example"])
        await queue.open(urls: ["matrix:x/bad"])

        // Assert
        #expect(activations.count == 1)
        #expect(Array(window.steps.dropFirst(2)) == [.navigatedFromOutside(.link(Self.account, second)), .refused(.unreadable)])
    }

    /// A `matrix:` link Fabric cannot read that arrives before the window is ready is said once the window is ready, after
    /// the newest destination queued before it opens; one queued before that destination is superseded by it.
    @Test func anUnreadableMatrixUriBeforeWindowReadyIsSaidAfterTheFirstFrame() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        await queue.open(urls: ["matrix:x/before"])
        await queue.navigate(to: .url(try Self.url(room: 1, event: 10)))
        await queue.open(urls: ["matrix:x/after"])
        let saidBeforeReady = window.refusals.count

        // Act
        await queue.windowReady(Self.services(window, rows: try await Rows()))

        // Assert
        #expect(saidBeforeReady == 0)
        #expect(window.destinations == [Self.event(room: 1, event: 10)])
        #expect(window.refusals == [.unreadable])
        #expect(window.steps.last == .refused(.unreadable))
    }

    /// A link Fabric cannot read alone before the window is ready is said once it is ready.
    @Test func anUnreadableMatrixUriAloneBeforeWindowReadyIsSaid() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        await queue.open(urls: ["matrix:u/"])

        // Act
        await queue.windowReady(Self.services(window, rows: try await Rows()))

        // Assert
        #expect(window.refusals == [.unreadable])
        #expect(window.lastStates == 0)
    }

    /// A window that is closed is opened before the navigation of every destination it shows: the window is brought
    /// forward for the destination before it navigates there, for an activation URL and a `matrix:` link alike, so
    /// whatever the navigation asks or says on the window (an account that is not signed in) begins on a window that is
    /// on screen.
    @Test func theWindowIsBroughtForwardBeforeEachNavigation() async throws {
        // Arrange
        let queue = ActivationQueue()
        let window = RecordingNavigator()
        window.shownAccount = Self.account
        await queue.windowReady(Self.services(window, rows: try await Rows()))
        let alice = try UserId("@alice:a.example")
        let event = Self.event(room: 1, event: 10)

        // Act
        await queue.open(.url(try Self.url(room: 1, event: 10)))
        await queue.open(urls: ["matrix:u/alice:a.example"])

        // Assert
        #expect(
            window.steps == [
                .broughtForward(event), .navigated(event), .broughtForward(.user(Self.account, alice)), .navigatedFromOutside(.user(Self.account, alice)),
            ])
    }

    /// The services of a queue over `window` and `rows`, resolving URLs directly.
    static func services(_ window: RecordingNavigator, rows: Rows) -> ActivationServices {
        ActivationServices(navigator: window, requests: rows, resolver: DirectResolver(), activator: RecordedActivations())
    }

    /// The URL of event `event` in room `room` of the test account.
    static func url(room: Int64, event: Int64) throws -> ActivationURL {
        ActivationURL(
            .notification(NotificationDestination(account: account, target: .event(room: try RoomNid(room), event: try EventNid(event), threadRoot: nil))))
    }

    /// The destination `DirectResolver` makes of that URL.
    static func event(room: Int64, event: Int64) -> Destination {
        .event(account, DirectResolver.room(room), DirectResolver.event(event), .main)
    }

    /// The test account.
    static let account = try! AccountKey("00112233445566778899aabbccddeeff")
}

/// Parks one destination's store lookup while the other answers immediately.
private struct DelayedActivationResolver: ActivationResolving {
    /// The first notification, whose resolution is delayed.
    let held: ActivationURL
    /// Released after the second notification lands.
    let gate: HeldGate
    /// Tells the test when the first lookup entered.
    let started: AsyncStream<Void>.Continuation

    /// Holds just the first lookup, then uses the normal test resolver.
    func destination(of url: ActivationURL) async -> ResolvedActivation {
        if url == held {
            started.yield(())
            await gate.pass()
        }
        return await DirectResolver().destination(of: url)
    }
}

/// A window that records what it was asked to open, and each time it was brought forward for a destination.
@MainActor
final class RecordingNavigator: DestinationNavigating {
    /// One thing the window was asked to do.
    enum Step: Equatable {
        /// Brought forward to show the destination.
        case broughtForward(Destination)
        /// Navigated to the destination.
        case navigated(Destination)
        /// Showed the destination with a reply that was not recorded in its message box.
        case keptReply(String, Destination)
        /// Said a reply that was not recorded, with its text.
        case saidReply(String)
        /// Brought forward to say why a link opened nothing.
        case refused(LinkRefusal)
        /// Navigated to a destination a link from another app named.
        case navigatedFromOutside(Destination)
    }

    /// Whether a link's question or notice shows, as a test sets it.
    var showsLinkSheet = false

    /// The account the window shows; none unless a test signs one in.
    var shownAccount: AccountKey?
    /// Every bring-forward and navigation, in order.
    private(set) var steps: [Step] = []
    /// How often the last state was shown.
    private(set) var lastStates = 0

    /// Nothing opened.
    init() {}

    /// The destinations opened, in order.
    var destinations: [Destination] {
        steps.compactMap { step in
            switch step {
            case .navigated(let destination), .navigatedFromOutside(let destination): destination
            case .broughtForward, .keptReply, .saidReply, .refused: nil
            }
        }
    }

    /// Records `destination`.
    func navigate(to destination: Destination) {
        steps.append(.navigated(destination))
    }

    /// Records `destination`, named by a link from another app.
    func navigateFromOutside(to destination: Destination) {
        steps.append(.navigatedFromOutside(destination))
    }

    /// Records the kept reply.
    func keepUnsentReply(_ text: UserText, at destination: Destination) {
        steps.append(.keptReply(text.revealForDisplay(), destination))
    }

    /// Records the reply said.
    func sayReplyNotKept(_ text: UserText) {
        steps.append(.saidReply(text.revealForDisplay()))
    }

    /// Records the bring-forward for `destination`.
    func bringForward(toShow destination: Destination) {
        steps.append(.broughtForward(destination))
    }

    /// Counts the request.
    func showLastState() {
        lastStates += 1
    }

    /// Records the refusal.
    func refuse(_ refusal: LinkRefusal) {
        steps.append(.refused(refusal))
    }

    /// The links refused, in order.
    var refusals: [LinkRefusal] {
        steps.compactMap { step in
            if case .refused(let refusal) = step {
                return refusal
            }
            return nil
        }
    }
}

/// `agent.sqlite`'s request rows, read through the production adapter over real files of the test's scratch folder:
/// appended to as the relay appends them, or replaced by a recreated file with a new identity.
final class Rows: ActivationRequestReading {
    /// The current file.
    private let current: Mutex<AgentStatusStore>

    /// A new file under a scratch folder.
    init() async throws {
        current = Mutex(try await Self.newFile())
    }

    /// The current file.
    var store: AgentStatusStore {
        current.withLock { $0 }
    }

    /// Appends a request for `url`, as the relay does; returns its sequence number.
    @discardableResult
    func append(_ url: ActivationURL) async throws -> ActivationSequence {
        try await store.appendActivation(url)
    }

    /// Replaces the file by a recreated one (a new file identity, sequence numbers from 1 again).
    func recreate() async throws {
        let file = try await Self.newFile()
        current.withLock { $0 = file }
    }

    /// The current file's identity.
    func fileIdentity() async throws(StoreFailure) -> AgentFileID {
        try await AgentActivationRequests(store: store).fileIdentity()
    }

    /// The current file's rows after `seq`.
    func requests(after seq: ActivationSequence) async throws(StoreFailure) -> [PendingActivation] {
        try await AgentActivationRequests(store: store).requests(after: seq)
    }

    /// `agent.sqlite` in a new scratch folder.
    private static func newFile() async throws -> AgentStatusStore {
        try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "agent-file")), profile: .host)
    }
}

/// Resolves event URLs to destinations whose identifiers are derived from the nids, with no store.
struct DirectResolver: ActivationResolving {
    /// The destination of `url`.
    func destination(of url: ActivationURL) async -> ResolvedActivation {
        guard case .notification(let notification) = url.destination, case .event(let room, let event, _) = notification.target else {
            return .lastState
        }
        return .destination(.event(notification.account, Self.room(room.value), Self.event(event.value), .main))
    }

    /// The room of nid `value`.
    static func room(_ value: Int64) -> RoomId {
        try! RoomId("!room\(value):fabric.test")
    }

    /// The event of nid `value`.
    static func event(_ value: Int64) -> EventId {
        try! EventId("$event\(value):fabric.test")
    }
}
