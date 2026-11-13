package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricMedia
package import FabricUI

/// The window timelines' source of link previews (ES 1.5.8): the window has one conversation timeline and one thread
/// timeline for every account it shows, so each ask goes to the shown account's media repository (FabricUI's
/// `RepositoryLinkPreviews`) as it was when the ask began; without an account shown, nothing is asked and nothing shows.
/// Every answer teaches `support` about the account's server, and a server known to offer no previews is not asked
/// until its recheck is due.
///
/// ```swift
/// let previews = WindowLinkPreviews(support: support)
/// let timeline = TimelineViewController(environment: TimelineEnvironment(..., previews: TimelineLinkPreviews(source: previews, ...)))
/// previews.use(session.linkPreviews, for: session.surface.key)
/// ```
package final class WindowLinkPreviews: LinkPreviewSource {
    /// The shown account's source and key, once an account is shown.
    package private(set) var current: (source: any LinkPreviewSource, account: AccountKey)?
    /// What each account's server showed of previews.
    package let support: LinkPreviewServerSupport
    /// The links each account's server refused this session, so a refusal the repository kept and hands out again for
    /// another row of the same link counts once.
    private var refused: [AccountKey: Set<PreviewURL>] = [:]

    /// A source with no account yet, learning into `support`.
    package init(support: LinkPreviewServerSupport) {
        self.support = support
    }

    /// Sends later asks to `source`, the repository of the newly shown `account`.
    package func use(_ source: any LinkPreviewSource, for account: AccountKey) {
        current = (source, account)
    }

    /// `account` left (signed out or removed): later asks go nowhere until another account is shown, and what was kept of
    /// its server's refusals goes, so the window keeps nothing of the departed account's media repository (its cache,
    /// its index and its store's readers).
    package func leave(_ account: AccountKey) {
        if current?.account == account {
            current = nil
        }
        refused[account] = nil
    }

    /// The shown account's preview of `permit`'s link; nothing to show without an account or while its server is known
    /// to offer none.
    package func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        guard let current, support.mayAsk(current.account) else {
            return .unavailable(.empty)
        }
        let outcome = await current.source.preview(permit)
        if case .unavailable(.network(.rejected(.forbidden, _))) = outcome {
            guard refused[current.account, default: []].insert(permit.url).inserted else {
                return outcome
            }
        }
        support.record(outcome, for: current.account)
        return outcome
    }

    /// The shown account's decoded image of a preview; none without an account.
    package func image(of image: PreviewImage) async -> CGImage? {
        guard let current else {
            return nil
        }
        return await current.source.image(of: image)
    }
}
