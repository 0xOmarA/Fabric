internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import Foundation
internal import os

/// The restriction alert of DESIGN 3.24.8 (`M_USER_SUSPENDED`, `M_USER_LOCKED`; client-server-api "Account suspension"
/// and "Account locking"): when the server reports the shown account suspended or locked, the window says so once in
/// Slack's one-button alert, with Contact Server Support… before OK when the homeserver's support document
/// (`/.well-known/matrix/support`) lists a support page or an email contact. The alert shows once per restriction: it
/// shows again only after the restriction was lifted and came back, or for the other kind.
@MainActor
final class RestrictionAlerts {
    /// The window.
    private weak var window: MainWindowController?
    /// The restriction each account was last alerted for.
    private var alerted: [AccountKey: AccountRestriction] = [:]
    /// The support reads.
    private let tasks = ModelTasks()

    /// The alerts of `window`.
    init(window: MainWindowController) {
        self.window = window
    }

    /// The shown `session` is restricted as `fact` says now: alerts when this is a new restriction.
    func observe(_ fact: RestrictionFact, of session: AccountSession) {
        let key = session.surface.key
        guard case .restricted(let restriction, _) = fact else {
            alerted[key] = nil
            return
        }
        guard alerted[key] != restriction else {
            return
        }
        alerted[key] = restriction
        let directory = session.surface.links.directory
        let user = session.surface.account.userId
        let server = user.server.hostname
        tasks.spawn { [weak self, weak session] in
            let support = await Self.supportPage(directory)
            guard let self, let session, let window = self.window else {
                return
            }
            let alert = RestrictionAlert(restriction, user: user, server: server, support: support == nil ? .notOffered : .offered)
            session.ui.alert(alert, on: window.window) { [weak window] button in
                if button == .contactServerSupport, let support {
                    window?.openExternal(support)
                }
            }
        }
    }

    /// Where Contact Server Support… leads: the support document's page, else its first email contact as a `mailto:`
    /// link; nil when the document lists neither or cannot be read.
    static func supportPage(_ directory: DirectoryReader) async -> URL? {
        let support: ServerSupport
        do throws(NetworkFailure) {
            support = try await directory.supportContacts()
        } catch {
            Log.ui.notice("the server's support document could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
        if let page = support.page, let url = URL(string: page), url.scheme == "https" || url.scheme == "http" {
            return url
        }
        if let email = support.contacts.lazy.compactMap(\.email).first, let url = URL(string: "mailto:\(email)") {
            return url
        }
        return nil
    }
}
