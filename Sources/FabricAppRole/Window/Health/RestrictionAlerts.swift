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
    /// A restriction reported continuously, from its first read to the alert the host accepts.
    private struct Occurrence {
        /// The fact's revision changes when it lifts, changes kind, or leaves a pending presentation.
        let revision: UInt64
        /// The window scope that started the read.
        let scope: UInt64
        /// The current restriction kind.
        let kind: AccountRestriction
        /// The window accepted the alert or already delivered its answer.
        var presented = false
    }

    /// The most recent occurrence per account, including any read that is still pending.
    private var occurrences: [AccountKey: Occurrence] = [:]
    /// Advances when another occurrence begins.
    private var nextRevision: UInt64 = 0
    /// Changes when the window's shown session changes, including a later return to the same session.
    private var scopeRevision: UInt64 = 0
    /// The currently displayed prompt and its originating account.
    private var visible: (account: AccountKey, prompt: ShownPrompt)?
    /// The support reads.
    private let tasks = ModelTasks()

    /// The alerts of `window`.
    init(window: MainWindowController) {
        self.window = window
    }

    /// Leaving a scope invalidates its pending read and dismisses its alert. Returning preserves earlier accepted alerts.
    func shownScopeChanged() {
        scopeRevision &+= 1
        occurrences = occurrences.filter { $0.value.presented }
        tasks.cancelAll()
        dismissVisible()
    }

    /// Watches the shown account. A read and an alert belong to one continuous occurrence of the restriction.
    func observe(_ fact: RestrictionFact, of session: AccountSession) {
        let key = session.surface.key
        guard case .restricted(let kind, _) = fact else {
            invalidate(key)
            return
        }
        guard occurrences[key]?.kind != kind, let host = window?.window else {
            return
        }
        invalidate(key)
        nextRevision &+= 1
        let revision = nextRevision
        occurrences[key] = Occurrence(revision: revision, scope: scopeRevision, kind: kind)
        let directory = session.surface.links.directory
        tasks.spawn { [weak self, weak session, weak host] in
            let support = await Self.supportPage(directory)
            guard let self, let session, let host, self.isCurrent(session, revision: revision, host: host) else {
                return
            }
            self.offerAlert(in: session, revision: revision, on: host, support: support)
        }
    }

    /// Discards a lifted or replaced fact before closing any prompt whose answer may arrive as it closes.
    private func invalidate(_ key: AccountKey) {
        guard occurrences.removeValue(forKey: key) != nil else {
            return
        }
        tasks.cancelAll()
        if visible?.account == key {
            dismissVisible()
        }
    }

    /// Closes the old prompt before its account or fact can cease to own an answer.
    private func dismissVisible() {
        let prompt = visible?.prompt
        visible = nil
        prompt?.dismiss()
    }

    /// A late read has authority only for the same account, revision, and host window.
    private func isCurrent(_ session: AccountSession, revision: UInt64, host: NSWindow) -> Bool {
        guard let occurrence = occurrences[session.surface.key], occurrence.revision == revision,
              occurrence.scope == scopeRevision,
              session.ui.isLive, window?.session === session, window?.window === host,
              case .restricted(let current, _) = session.health.restriction else {
            return false
        }
        return current == occurrence.kind
    }

    /// Marks an occurrence only when its host mounted the prompt or returned an immediate answer.
    private func offerAlert(in session: AccountSession, revision: UInt64, on host: NSWindow, support: URL?) {
        let account = session.surface.key
        let user = session.surface.account.userId
        guard isCurrent(session, revision: revision, host: host), let occurrence = occurrences[account] else {
            return
        }
        let offer: SupportOffer = support == nil ? .notOffered : .offered
        let alert = RestrictionAlert(occurrence.kind, user: user, server: user.server.hostname, support: offer)
        let prompt = session.ui.alert(alert, on: host) { [weak self, weak session, weak host] button in
            guard let self, let session, let host, self.isCurrent(session, revision: revision, host: host) else {
                return
            }
            self.occurrences[account]?.presented = true
            if button == .contactServerSupport, let support {
                self.window?.openExternal(support)
            }
        }
        guard isCurrent(session, revision: revision, host: host) else {
            prompt?.dismiss()
            return
        }
        if let prompt {
            occurrences[account]?.presented = true
            visible = (account, prompt)
            prompt.whenGone { [weak self, weak prompt] in
                if self?.visible?.prompt === prompt {
                    self?.visible = nil
                }
            }
        } else if occurrences[account]?.presented == false {
            occurrences[account] = nil
        }
    }

    /// Where Contact Server Support… leads: the support document's page, else its first email contact as a `mailto:`
    /// link; nil when the document lists neither or cannot be read.
    static func supportPage(_ directory: DirectoryReader) async -> URL? {
        let support: ServerSupport
        do throws(NetworkFailure) {
            support = try await directory.supportContacts()
        } catch {
            Log.ui.notice("the server's support document could not be read: \(cases: error)")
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
