package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricProtocol
package import FabricStore
package import FabricSync

/// The Mentions list's older pages from the server (DESIGN.md 3.5.6; spec `push.md` "Listing Notifications"): one
/// `GET /notifications?only=highlight` page at a time, newest first, from `from` (the newest when absent).
///
/// Each reported event is stored unplaced in its room, as an event fetched by ID is (`FetchedEventSettlement`: an
/// encrypted one decrypts, a redaction already known applies), and gets a highlight record in the history the list
/// reads (`ServerHighlights`), all in one commit; the list's live query then shows them. A record the ledger made here
/// stays as it is, and so does an event of a room outside the account's room list, which gets no record.
///
/// Each notification's event is read with the notification's `room_id` as its room: the servers send it without its own.
///
/// A server answers with a `next_token` even under its last page (Synapse does), so a page with no notifications ends
/// the list as much as an absent token does. A server without the endpoint (`404` or `M_UNRECOGNIZED`) is `unsupported`:
/// the list can say the server keeps no older mentions instead of offering to load them again.
///
/// ```swift
/// let page = try await loader.page(from: nil, trace: .random())
/// if case .more(let next) = page.next { remember(next) }
/// ```
package struct OlderMentionsLoader: Sendable {
    /// The notifications a page asks for.
    package static let pageSize: Int64 = 20

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The writer of the pages.
    private let writer: FencedWriter
    /// The follow-up writes of stored events.
    private let settlement: FetchedEventSettlement
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource

    /// A loader for `account`'s store, committing through `writer` on `time`'s continuous clock.
    package init(sender: any RequestSender, account: AccountKey, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource) {
        self.sender = sender
        scope = .account(account)
        self.writer = writer
        self.settlement = settlement
        self.time = time
    }

    /// Fetches and stores the page at `from`.
    package func page(from: String?, trace: TraceID) async throws(OlderMentionsFailure) -> OlderMentionsPage {
        let received: Received<GetNotificationsResponse>
        do {
            received = try await sender.read(
                GetNotifications(from: from, limit: Self.pageSize, only: "highlight"), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch .rejected(.unrecognized, _), .rejected(_, status: 404) {
            throw .unsupported
        } catch {
            throw .network(error)
        }
        let reported = received.value.notifications
        let rooms = Dictionary(grouping: reported, by: \.roomId).mapValues { notifications in notifications.map(Self.event(of:)) }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        let committed: Committed<Int>
        do {
            committed = try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) -> Int in
                var added = 0
                for (room, notifications) in rooms.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    let sorted = ReceivedRoomEvents(notifications, room: room, wireOrder: .newestFirst, arrival: .fetchedById)
                    try settlement.storeUnplaced(sorted, members: [], in: &txn)
                    for envelope in sorted.envelopes {
                        let root: EventId? =
                            if case .present(let relatesTo) = RelatesTo.read(from: envelope.content), case .thread(let target, _)? = relatesTo.relation {
                                target
                            } else {
                                nil
                            }
                        if case .recorded = try ServerHighlights.record(envelope.eventId, room: room, threadRoot: root, in: &txn) {
                            added += 1
                        }
                    }
                }
                return added
            }
        } catch {
            throw .store(error)
        }
        let next: OlderMentionsNext =
            switch received.value.nextToken {
            case .some(let token) where !reported.isEmpty && !token.isEmpty: .more(token)
            default: .end
            }
        return OlderMentionsPage(reported: reported.count, added: committed.value, next: next, version: committed.record.version)
    }

    /// The notification's event, its room the notification's `room_id`. Both servers send the event without its own
    /// `room_id` (Synapse formats it without one, tuwunel sends the sync form), which the envelope decoding of the generated
    /// response refuses as malformed: every event of every page was then left out, and the list ended with nothing
    /// added (2026-11-15). An event whose own `room_id` names another room stays malformed and is left out.
    static func event(of notification: GetNotificationsResponseNotifications) -> ReceivedEvent {
        guard let document = try? notification.event.event.raw.document() else {
            return notification.event
        }
        return ReceivedEvent(event: TimelineEvent.decode(document.root, room: .container(notification.roomId)))
    }
}

/// One stored page of the server's mentions.
package struct OlderMentionsPage: Sendable, Equatable {
    /// The notifications the server listed.
    package let reported: Int
    /// The mentions the history did not have.
    package let added: Int
    /// What follows.
    package let next: OlderMentionsNext
    /// The store version of the page's commit, which a list shows the page's mentions from; nil for a page not committed
    /// here (a test's scripted page).
    package let version: StoreVersion?

    /// A page from its parts.
    package init(reported: Int, added: Int, next: OlderMentionsNext, version: StoreVersion? = nil) {
        self.reported = reported
        self.added = added
        self.next = next
        self.version = version
    }
}

/// What follows a page of the server's mentions.
package enum OlderMentionsNext: Sendable, Equatable {
    /// Another page, from this token.
    case more(String)
    /// None: the server listed every mention it keeps.
    case end
}

/// Why a page of the server's mentions was not stored.
package enum OlderMentionsFailure: Error, Sendable, Equatable {
    /// The server has no notifications list.
    case unsupported
    /// The request failed.
    case network(NetworkFailure)
    /// The store could not be written.
    case store(StoreFailure)
}

extension AccountRuntime {
    /// An `OlderMentionsLoader` over this lease: its writer, with DC's settlement decrypting every reported event through
    /// the lease's own decryption service, as `threadLoader` does. The app's Mentions list keeps it with `leaseScoped`.
    ///
    /// ```swift
    /// let mentions = runtime.leaseScoped(OlderMentionsLoader.self) { runtime.olderMentionsLoader(sender: sender, time: time) }
    /// ```
    package nonisolated func olderMentionsLoader(sender: any RequestSender, time: TimeSource) -> OlderMentionsLoader {
        let settlement = FetchedEventSettlement(account: context.user, payloads: DecryptionPayloads(decryption: owner.assembly.services.decryption))
        return OlderMentionsLoader(sender: sender, account: account, writer: writer, settlement: settlement, time: time)
    }
}
