package import FabricAPI
package import FabricCore
package import FabricMedia

/// What the app knows about each account's server and URL previews, learnt from the answers to the previews it asks
/// for anyway, never from a request of its own, and kept on this Mac so a relaunch does not ask again.
///
/// A server offers no previews when it does not recognise the preview endpoint at all, or when it refused the last
/// `refusalsForDisabled` previews in a row with no preview between them (tuwunel and Synapse refuse every URL while
/// previews are turned off). While a server is known to offer none, its timelines ask nothing and Settings shows no
/// preview rows; after `recheckAfter` one ask goes through again, so a server that turns previews on is noticed. Any
/// preview it gives clears what was known.
///
/// ```swift
/// let support = LinkPreviewServerSupport(store: preferences, now: { clock.now() })
/// if support.mayAsk(account) { support.record(await source.preview(permit), for: account) }
/// ```
package final class LinkPreviewServerSupport {
    /// The refusals in a row after which a server counts as offering no previews.
    package static let refusalsForDisabled = 3
    /// How long a server known to offer none is not asked.
    package static let recheckAfter = Duration.seconds(7 * 86_400)

    /// Where the knowledge is kept.
    private let store: any LinkPreviewSupportStore
    /// The wall clock.
    private let now: () -> ServerInstant

    /// Knowledge kept in `store`, timed by `now`.
    package init(store: any LinkPreviewSupportStore, now: @escaping () -> ServerInstant) {
        self.store = store
        self.now = now
    }

    /// What is known of `account`'s server.
    package func support(of account: AccountKey) -> LinkPreviewSupport {
        store.linkPreviewSupport[account.rawValue] ?? .unknown
    }

    /// Whether a preview may be asked of `account`'s server now: always, unless it is known to offer none and the
    /// recheck is not due.
    package func mayAsk(_ account: AccountKey) -> Bool {
        guard case .notOffered(let since) = support(of: account) else {
            return true
        }
        return now().milliseconds - since.milliseconds >= Int64(Self.recheckAfter.components.seconds) * 1_000
    }

    /// Whether `account`'s server is known to offer no previews (Settings leaves the rows out).
    package func offersNone(_ account: AccountKey) -> Bool {
        if case .notOffered = support(of: account) { true } else { false }
    }

    /// Learns from one answer of `account`'s server.
    package func record(_ outcome: LinkPreviewOutcome, for account: AccountKey) {
        let before = support(of: account)
        let after: LinkPreviewSupport
        switch (outcome, before) {
        case (.preview, _):
            after = .unknown
        case (.unavailable(.network(.rejected(.unrecognized, _))), _):
            after = .notOffered(since: now())
        case (.unavailable(.network(.rejected(.forbidden, _))), .notOffered):
            after = .notOffered(since: now())
        case (.unavailable(.network(.rejected(.forbidden, _))), .refused(let count)) where count + 1 >= Self.refusalsForDisabled:
            after = .notOffered(since: now())
        case (.unavailable(.network(.rejected(.forbidden, _))), .refused(let count)):
            after = .refused(count + 1)
        case (.unavailable(.network(.rejected(.forbidden, _))), .unknown):
            after = .refused(1)
        case (.unavailable, _):
            after = before
        }
        guard after != before else {
            return
        }
        var all = store.linkPreviewSupport
        all[account.rawValue] = after == .unknown ? nil : after
        store.linkPreviewSupport = all
    }
}

/// What is known of one server's previews.
nonisolated package enum LinkPreviewSupport: Sendable, Equatable {
    /// Nothing against it: previews are asked for.
    case unknown
    /// It refused this many previews in a row, fewer than make it count as offering none.
    case refused(Int)
    /// It offers no previews, as learnt at this instant.
    case notOffered(since: ServerInstant)
}

/// Where the knowledge is kept, by account key: the window preferences in the app, memory in tests.
package protocol LinkPreviewSupportStore: AnyObject {
    /// The knowledge of every account that has any.
    var linkPreviewSupport: [String: LinkPreviewSupport] { get set }
}

/// The knowledge in memory.
package final class MemoryLinkPreviewSupportStore: LinkPreviewSupportStore {
    /// The knowledge.
    package var linkPreviewSupport: [String: LinkPreviewSupport] = [:]

    /// Nothing known.
    package init() {}
}

/// Whether Settings offers the link preview rows (3.24.7): only while some signed-in full account's server may give
/// previews, never a control nothing can honour.
nonisolated package enum LinkPreviewReach: Sendable, Equatable {
    /// The rows show.
    case offered
    /// Every signed-in account is a guest, and a guest never previews (ES 1.4.7).
    case guestsOnly
    /// Every full account's server is known to offer no previews.
    case notOfferedByServer

    /// The reach for the signed-in accounts `accounts` (with their token access) under `support`; offered while no
    /// account is signed in.
    @MainActor
    package static func of(_ accounts: [(account: AccountKey, access: TokenAccess)], support: LinkPreviewServerSupport) -> LinkPreviewReach {
        guard !accounts.isEmpty else {
            return .offered
        }
        let full = accounts.filter { if case .member = $0.access { true } else { false } }
        guard !full.isEmpty else {
            return .guestsOnly
        }
        return full.allSatisfy { support.offersNone($0.account) } ? .notOfferedByServer : .offered
    }
}
