package import FabricCore
internal import FabricNotify
internal import Foundation
package import FabricPresentation
internal import FabricRichText
package import FabricRuntime
package import FabricStore
internal import os

/// The UI role's activation queue (PN 1.8.7, ES 1.8.2, DESKTOP-10): every way a destination reaches the UI ends here.
///
/// | Source | How it arrives |
/// |--------|----------------|
/// | a click macOS delivered to this process | the notification response router's `.ui` routing (`navigate(to:)`) |
/// | an `x-fabric-open:` URL (cold launch or while running, F-PN5) | `application(_:open:)` (`open(_:)`) |
/// | a `matrix:` URI opened from outside Fabric (the registered scheme, ES 1.8.2) | `application(_:open:)` (`open(urls:)`), for the account the window shows |
/// | a click the headless role received | an `activation_request` row in `agent.sqlite`, read at window-ready, on `activationRequested` and at every activation (`checkRequests()`) |
///
/// Destinations that arrive before the store and window are ready are queued and the newest is opened right after the
/// first frame. Request rows are consumed by position alone (round 3: R3-NOTIFICATIONS-09): the queue keeps the
/// consumed position (`agent_file.file_id`, `seq`) in memory, reads the rows newer than it, navigates to the newest,
/// records it and activates the app; a recreated `agent.sqlite` has a new file identity, which resets the position, so
/// requests of the new file are never skipped as already consumed. The agent deletes every row 30 s after appending it,
/// so a request older than that can never move a starting UI.
///
/// ```swift
/// let queue = ActivationQueue()
/// let router = NotificationResponseRouter(routing: .ui(queue), resolver: resolver, submitters: accounts)
/// queue.windowReady(ActivationServices(navigator: window, requests: requests, resolver: resolver, activator: app))
/// ```
@MainActor
package final class ActivationQueue: ActivationHandler {
    /// Whether destinations can be opened yet.
    private var phase = QueuePhase.waiting([])
    /// The newest request row this process opened.
    private var consumed = ConsumedPosition.none
    /// Whether a request check runs, and whether another was asked for meanwhile.
    private var checking = RequestCheck.idle
    /// The newest landing requested, so a slow store read cannot reopen an earlier click.
    private var landing = 0
    /// Counts for tests and diagnostics.
    package private(set) var statistics = ActivationStatistics()

    /// A queue that holds every destination until the window is ready.
    package init() {}

    /// The consumed position (tests and diagnostics).
    package var position: ConsumedPosition {
        consumed
    }

    /// The router's in-process navigation: opens `target` now, or queues it until the window is ready.
    package func navigate(to target: ActivationTarget) async {
        await open(target)
    }

    /// The router's Reply that could not be recorded: its conversation opens with the text in the message box and the
    /// notice that it was not sent, now or once the window is ready. Every queued reply is kept, never only the newest.
    package func keep(_ reply: UnsentReply) async {
        await open(QueuedActivation.reply(reply))
    }

    /// Opens `target` now, or queues it until the window is ready.
    package func open(_ target: ActivationTarget) async {
        await open(QueuedActivation.target(target))
    }

    /// The URLs handed to `application(_:open:)`, and the link texts that come in through the window (File › Open
    /// Link…, the search field's "Go to message"): `x-fabric-open:` activations, and `matrix:` URIs (spec appendices,
    /// "Matrix URI scheme") and matrix.to links, which open for the account the window shows with the action they ask
    /// for; other URLs are not the queue's. A URL either codec refuses is logged and counted, never dropped silently: an `x-fabric-open:` URL
    /// brings the window forward as it was, and a `matrix:` URI Fabric cannot read brings it forward saying so
    /// (`DestinationNavigating.refuse(_:)`), since the person pressed it in another app and nothing else would answer.
    ///
    /// `origin` says where the texts came from: another app (`application(_:open:)`), or the window (Open Link…, the
    /// search field), whose questions do not say "opened from outside Fabric". A burst of links in one call collapses to
    /// its newest (one link at a time): the earlier ones are dropped unread and counted, never looked up; when the newest
    /// is unreadable, one notice says how many of the burst were.
    ///
    /// A text longer than any link (`PastedLink.maximumLength`) is refused as an unreadable link is, before any of it is
    /// read.
    package func open(urls: [String], origin: LinkOrigin = .outside) async {
        var newest: QueuedActivation?
        var links = 0
        var unreadable = 0
        for text in urls {
            if PastedLink.isTooLong(text) {
                // Refused before any of it is read, and counted as one more link of the burst Fabric cannot open, so the
                // burst's one notice says it too.
                Log.launch.error("a link longer than any link Fabric opens was refused")
                statistics.refusedURLs += 1
                links += 1
                unreadable += 1
                newest = .refused(.unreadable)
            } else if text.hasPrefix(ActivationURL.scheme + ":") {
                do {
                    await open(.url(try ActivationURL(parsing: text)))
                } catch {
                    Log.launch.error("an activation URL was refused: \(cases: error)")
                    statistics.refusedURLs += 1
                    await open(.lastState)
                }
            } else if Self.namesMatrixLink(text) {
                links += 1
                if let link = MatrixLink.parse(text) {
                    newest = .link(link, origin)
                } else {
                    Log.launch.error("a matrix: or matrix.to link names nothing Fabric can open")
                    statistics.refusedURLs += 1
                    unreadable += 1
                    newest = .refused(.unreadable)
                }
            }
        }
        guard let newest else {
            return
        }
        statistics.droppedLinks += links - 1
        if links > 1 {
            Log.launch.notice("a burst of matrix: links collapsed to its newest; dropped: \(links - 1)")
        }
        if case .refused = newest, unreadable > 1 {
            await open(QueuedActivation.refused(.unreadableLinks(unreadable)))
        } else {
            await open(newest)
        }
    }

    /// A text a person asked Fabric to open as a link (the Service "Open in Fabric", text dropped on the Dock icon or on
    /// the window): a `matrix:` URI or a matrix.to link goes to `open(urls:)` and opens as one opened from another app
    /// does; anything else, an `x-fabric-open:` URL or a sign-in callback included, is refused as an unreadable link and
    /// said on the window, since the person asked and nothing else would answer. A text longer than any link is refused
    /// before any of it is read.
    package func open(linkText text: String) async {
        guard !PastedLink.isTooLong(text), Self.namesMatrixLink(text) else {
            Log.launch.error("a text handed to Fabric as a link is not one")
            statistics.refusedURLs += 1
            await open(QueuedActivation.refused(.unreadable))
            return
        }
        await open(urls: [text])
    }

    /// The prefix of a `matrix:` URI.
    private static let matrixScheme = "matrix:"

    /// Whether `text` is a `matrix:` URI or a matrix.to link: the forms `MatrixLink.parse` reads. Both open the same
    /// way, whichever way they came in (another app, File › Open Link…, the search field, the Service, a drop); one of
    /// these forms that names nothing Fabric can open is said on the window.
    private static func namesMatrixLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix(matrixScheme) || trimmed.hasPrefix("https://matrix.to/#/") || MatrixLink.parse(text) != nil
    }

    /// Opens `activation` now, or queues it until the window is ready.
    private func open(_ activation: QueuedActivation) async {
        switch phase {
        case .waiting(let queued):
            phase = .waiting(queued + [activation])
            statistics.queued += 1
        case .ready(let services):
            await carryOut(activation, with: services)
        }
    }

    /// The store and window are ready (after the first frame): the newest queued destination opens, and a link Fabric
    /// could not read that came after it is said on the window, then the request rows are read.
    package func windowReady(_ services: ActivationServices) async {
        guard case .waiting(let queued) = phase else {
            return
        }
        phase = .ready(services)
        for case .reply(let reply) in queued {
            await carryOut(reply, with: services)
        }
        // The newest destination opens; a link Fabric could not read that came after it is said too.
        let newest = queued.lastIndex(where: \.namesDestination) ?? queued.indices.last
        if let newest, !queued[newest].isReply {
            await carryOut(queued[newest], with: services)
        }
        if let last = queued.indices.last, last != newest, queued[last].isRefusal {
            await carryOut(queued[last], with: services)
        }
        await checkRequests()
    }

    /// Reads the request rows newer than the consumed position and opens the newest (window-ready,
    /// `activationRequested`, every activation). A check asked for while one runs runs again afterwards, so no row is
    /// missed and none is opened twice.
    package func checkRequests() async {
        guard case .ready(let services) = phase else {
            return
        }
        switch checking {
        case .running, .runningAgain:
            checking = .runningAgain
            return
        case .idle:
            checking = .running
        }
        while true {
            await checkOnce(services)
            guard case .runningAgain = checking else {
                checking = .idle
                return
            }
            checking = .running
        }
    }

    /// One read of the request rows.
    private func checkOnce(_ services: ActivationServices) async {
        let pending: [PendingActivation]
        let file: AgentFileID
        do {
            let all = try await services.requests.requests(after: .start)
            guard !all.isEmpty else {
                return
            }
            file = try await services.requests.fileIdentity()
            let start = consumed.readingStart(in: file)
            pending = all.filter { $0.seq > start }
        } catch {
            Log.launch.error("activation requests could not be read: \(cases: error)")
            return
        }
        guard let newest = pending.max(by: { $0.seq < $1.seq }) else {
            return
        }
        consumed = .consumed(file: file, seq: newest.seq)
        statistics.requestsOpened += 1
        let target: ActivationTarget
        do {
            target = .url(try ActivationURL(parsing: newest.url))
        } catch {
            Log.launch.error("an activation request held a URL this build refuses: \(cases: error)")
            target = .lastState
        }
        await carryOut(target, with: services)
    }

    /// Opens a queued activation: a target from the store, a `matrix:` link in the account the window shows. A link
    /// that arrives with no account shown, or names nothing the window opens, is logged, counted, and said on the window,
    /// which comes forward to say it (`DestinationNavigating.refuse(_:)`). The window a
    /// destination shows in is brought forward before the navigation (`DestinationNavigating.bringForward(toShow:)`),
    /// so whatever the navigation asks or says on it begins on a window that is on screen.
    private func carryOut(_ activation: QueuedActivation, with services: ActivationServices) async {
        switch activation {
        case .target(let target):
            await carryOut(target, with: services)
        case .reply(let reply):
            await carryOut(reply, with: services)
        case .link(let link, let origin):
            landing += 1
            guard let account = services.navigator.shownAccount else {
                Log.launch.error("a matrix: URL arrived with no signed-in account shown")
                statistics.refusedURLs += 1
                refuse(.noAccount, with: services)
                return
            }
            guard case .destination(let destination) = DestinationParser.resolve(link, in: account) else {
                Log.launch.error("a matrix: URL names nothing Fabric can open")
                statistics.refusedURLs += 1
                refuse(.unreadable, with: services)
                return
            }
            // A newer link replaces the sheet an older one shows, where the person already is.
            let replacing = services.navigator.showsLinkSheet
            if !replacing {
                services.navigator.bringForward(toShow: destination)
            }
            switch origin {
            case .outside: services.navigator.navigateFromOutside(to: destination)
            case .window: services.navigator.navigate(to: destination)
            }
            statistics.opened += 1
            if !replacing {
                services.activator.activateForDestination()
            }
        case .refused(let refusal):
            refuse(refusal, with: services)
        }
    }

    /// Says on the window why a link opened from outside Fabric opened nothing, and brings the app forward to show it,
    /// unless an older link's sheet already shows there, which the notice replaces.
    private func refuse(_ refusal: LinkRefusal, with services: ActivationServices) {
        let replacing = services.navigator.showsLinkSheet
        services.navigator.refuse(refusal)
        if !replacing {
            services.activator.activateForDestination()
        }
    }

    /// Opens `reply`'s conversation with its text in the message box. A conversation the store cannot name now (the
    /// reason the reply was not recorded) brings the window forward and says the text in a message, so it is still
    /// there to copy.
    private func carryOut(_ reply: UnsentReply, with services: ActivationServices) async {
        statistics.repliesKept += 1
        switch await services.resolver.destination(of: ActivationURL(.notification(reply.destination))) {
        case .destination(let destination):
            services.navigator.bringForward(toShow: destination)
            services.navigator.keepUnsentReply(reply.text, at: destination)
        case .lastState:
            services.navigator.showLastState()
            services.navigator.sayReplyNotKept(reply.text)
        }
        services.activator.activateForDestination()
    }

    /// Resolves `target` from the store, brings forward the window its destination shows in, navigates, and brings the
    /// app forward.
    private func carryOut(_ target: ActivationTarget, with services: ActivationServices) async {
        landing += 1
        let requested = landing
        switch target {
        case .lastState:
            services.navigator.showLastState()
        case .url(let url):
            let resolved = await services.resolver.destination(of: url)
            guard requested == landing else { return }
            switch resolved {
            case .destination(let destination):
                services.navigator.bringForward(toShow: destination)
                services.navigator.navigate(to: destination)
            case .lastState: services.navigator.showLastState()
            }
        }
        statistics.opened += 1
        services.activator.activateForDestination()
    }
}

/// What the queue needs once the window is ready.
@MainActor
package struct ActivationServices {
    /// The window that navigates.
    package let navigator: any DestinationNavigating
    /// The request rows of `agent.sqlite`.
    package let requests: any ActivationRequestReading
    /// Turns URLs into destinations from the store.
    package let resolver: any ActivationResolving
    /// Brings the app forward.
    package let activator: any ApplicationActivating

    /// Services from their parts.
    package init(
        navigator: any DestinationNavigating, requests: any ActivationRequestReading, resolver: any ActivationResolving, activator: any ApplicationActivating
    ) {
        self.navigator = navigator
        self.requests = requests
        self.resolver = resolver
        self.activator = activator
    }
}

/// The window's navigation as the queue drives it.
@MainActor
package protocol DestinationNavigating: AnyObject {
    /// The account the window shows, which a `matrix:` URL opened from outside Fabric is for; `nil` with none signed in.
    var shownAccount: AccountKey? { get }
    /// Shows `destination` from the store (no network, N17).
    func navigate(to destination: Destination)
    /// Brings forward the window `destination` shows in, opening it when it is closed, placed first on the display the
    /// run asks for, before `navigate(to:)` shows it: a navigation of a closed window would show nothing, and a sheet it
    /// begins on a window that is not on screen (an account that is not signed in) would run as a window of its own on
    /// the main display.
    func bringForward(toShow destination: Destination)
    /// Brings the window forward as it was (a click whose destination this build cannot open).
    func showLastState()
    /// Shows `destination`'s conversation with `text`, a notification's Reply that was not recorded, after its draft in
    /// the message box, and the box's notice says it was not sent.
    func keepUnsentReply(_ text: UserText, at destination: Destination)
    /// Says, with the text, that a notification's Reply was not sent and its conversation cannot be opened now.
    func sayReplyNotKept(_ text: UserText)
    /// Brings the window forward and says why a link opened from outside Fabric opened nothing (DESIGN 3.0: no press
    /// ends without a word).
    func refuse(_ refusal: LinkRefusal)
    /// Shows what a link from another app names, as `navigate(to:)` does, except that nothing another party can see
    /// happens before the person agreed in the window, and its question says the link came from outside Fabric.
    func navigateFromOutside(to destination: Destination)
    /// Whether the window shows a link's question or notice, which a newer link replaces without bringing the app
    /// forward again.
    var showsLinkSheet: Bool { get }
}

/// Why a link opened nothing.
nonisolated package enum LinkRefusal: Sendable, Equatable {
    /// The link names nothing Fabric opens: a `matrix:` URI it cannot read, or a scheme it does not open.
    case unreadable
    /// The message is known to belong to a different conversation.
    case messageNotFound
    /// A `matrix:` URI arrived while no signed-in account is shown, so there is no account to open it in.
    case noAccount
    /// A message's `ftp:` or `magnet:` link: Fabric opens web and mail links only, so nothing is handed to another app.
    case kindNotOpened
    /// The newest of a burst of `matrix:` URIs was unreadable, and so were this many of the burst: said once.
    case unreadableLinks(Int)
}

/// Brings the app forward after a navigation (PN 1.8.7 step 4, W0-3 fallbacks).
@MainActor
package protocol ApplicationActivating: AnyObject {
    /// Activates the app; when macOS refuses, asks for the user's attention instead.
    func activateForDestination()
    /// Asks AppKit to quit the app as its Quit menu item does (a request to quit Fabric the headless role passed on,
    /// `quitRequested`).
    func requestQuit()
}

extension ApplicationActivating {
    /// Ignores the request: a double that never quits.
    package func requestQuit() {}
}

/// The `activation_request` rows as the UI reads them.
nonisolated package protocol ActivationRequestReading: Sendable {
    /// The identity of the current `agent.sqlite`, which changes when the file is recreated.
    func fileIdentity() async throws(StoreFailure) -> AgentFileID
    /// The rows newer than `seq`, oldest first.
    func requests(after seq: ActivationSequence) async throws(StoreFailure) -> [PendingActivation]
}

/// One activation request row.
nonisolated package struct PendingActivation: Sendable, Equatable {
    /// Its sequence number.
    package let seq: ActivationSequence
    /// Its `x-fabric-open:` URL text.
    package let url: String

    /// A row from its parts.
    package init(seq: ActivationSequence, url: String) {
        self.seq = seq
        self.url = url
    }
}

/// `agent.sqlite` as the request reader.
nonisolated package struct AgentActivationRequests: ActivationRequestReading {
    /// The file.
    private let store: AgentStatusStore

    /// A reader of `store`.
    package init(store: AgentStatusStore) {
        self.store = store
    }

    /// `agent_file.file_id`, written with the file's first use (PN 1.10.2).
    package func fileIdentity() async throws(StoreFailure) -> AgentFileID {
        try await store.fileID()
    }

    /// The rows after `seq`.
    package func requests(after seq: ActivationSequence) async throws(StoreFailure) -> [PendingActivation] {
        try await store.activations(after: seq).map { PendingActivation(seq: $0.seq, url: $0.url) }
    }
}

/// The newest request row this process opened (PN 1.8.7 step 4), kept in memory only.
nonisolated package enum ConsumedPosition: Sendable, Equatable {
    /// None yet: every row of the file is newer.
    case none
    /// The row `seq` of the file `file`.
    case consumed(file: AgentFileID, seq: ActivationSequence)

    /// The sequence number after which rows of `file` are new: the consumed one in the same file, otherwise the start.
    package func readingStart(in file: AgentFileID) -> ActivationSequence {
        switch self {
        case .consumed(let consumedFile, let seq) where consumedFile == file: seq
        case .consumed, .none: .start
        }
    }
}

/// Counts of one queue, so tests check its rules with numbers.
nonisolated package struct ActivationStatistics: Sendable, Equatable {
    /// Destinations queued before the window was ready.
    package var queued = 0
    /// Destinations opened.
    package var opened = 0
    /// Request rows opened.
    package var requestsOpened = 0
    /// `x-fabric-open:` URLs refused by the codec, and `matrix:` URLs that name nothing Fabric opens or arrived with no
    /// account to open them in.
    package var refusedURLs = 0
    /// Notification replies that were not recorded and went back into their conversation (or were said).
    package var repliesKept = 0
    /// `matrix:` URIs of a burst dropped for the burst's newest, unread and never looked up.
    package var droppedLinks = 0
}

/// Something the queue opens once the window is ready.
nonisolated private enum QueuedActivation: Sendable {
    /// A notification's or the agent's target.
    case target(ActivationTarget)
    /// A `matrix:` URI or matrix.to link, from another app or typed in the window.
    case link(MatrixLink, LinkOrigin)
    /// A notification's Reply that was not recorded.
    case reply(UnsentReply)
    /// A `matrix:` URI opened from outside Fabric that Fabric could not read, said once the window is ready.
    case refused(LinkRefusal)

    /// Whether it is a link Fabric could not read.
    var isRefusal: Bool {
        if case .refused = self {
            return true
        }
        return false
    }

    /// Whether it names a destination, rather than only bringing the window forward as it was.
    var namesDestination: Bool {
        switch self {
        case .target(.url), .link, .reply: true
        case .target(.lastState), .refused: false
        }
    }

    /// Whether it is a kept reply, which is carried out whatever came after it.
    var isReply: Bool {
        if case .reply = self { true } else { false }
    }
}

/// Whether the queue can open destinations.
@MainActor
private enum QueuePhase {
    /// Not yet: these arrived meanwhile, oldest first.
    case waiting([QueuedActivation])
    /// The window is ready.
    case ready(ActivationServices)
}

/// Whether a request check runs.
nonisolated private enum RequestCheck {
    /// No.
    case idle
    /// One runs.
    case running
    /// One runs and another was asked for.
    case runningAgain
}
