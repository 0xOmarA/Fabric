package import FabricAccount
package import FabricAPI
internal import FabricCore
package import FabricRuntime
internal import FabricSync
internal import os

/// Settings › Accounts › Server Settings' identity server (DESIGN 3.24.4; client-server-api "Identity server account
/// data"; identity-service-api.md): which identity server the account uses, from its `m.identity_server` account data
/// and the homeserver's discovery (`.well-known`'s `m.identity_server`, the suggestion), changing it after checking the
/// server answers, and turning it off.
///
/// - The row is offered only to a full account whose server lets it bind addresses (`m.3pid_changes` not disabled,
///   `contactBinding`): an identity server is only good for finding people and being found, and neither works where the
///   homeserver forbids it. While the server's facts are unread the row is absent.
/// - Reading the row sends nothing to any identity server: the selection is the store's, the suggestion an anonymous
///   read of the homeserver's own `.well-known`.
/// - Choosing a server first checks it (`IdentitySession.check`: https, the v2 status check, a registration with an
///   OpenID token, its terms when it has any, `/hash_details`), and only a server that passed is written. Choosing None
///   writes `"base_url": null`; the session logs out of the old server at its next identity request.
/// - The row follows another client's change of `m.identity_server`: its owner reads it again whenever the account's
///   account data changes (`AccountSettings.identityServer`).
///
/// ```swift
/// let row = settings.identityServer
/// await row.refresh()
/// let change = await row.use("https://id.example.org", interaction: .user(sheet))
/// ```
package final class IdentityServerSettings {
    /// Called after `offer` changed.
    package var changed: () -> Void = {}
    /// What the row shows, as last read.
    package private(set) var offer = IdentityServerOffer.unknown
    /// Whether the chosen server's terms are accepted, as last read: email invitations need them.
    package private(set) var terms = IdentityTermsState.noServer
    /// The account's identity features.
    private let identity: AccountIdentity
    /// What the account's server allows.
    private let permissions: ServerAccountPermissions
    /// The account's access now.
    private let access: () -> AccountAccess
    /// The suggestion once read.
    private var suggestion: IdentityServerRecommendation?
    /// The name of the homeserver whose discovery suggests a server ("example.org").
    package let homeserverName: String

    /// The row of an account of the homeserver `homeserverName` with `identity`, `permissions` and `access`.
    package init(homeserverName: String, identity: AccountIdentity, permissions: ServerAccountPermissions, access: @escaping () -> AccountAccess) {
        self.homeserverName = homeserverName
        self.identity = identity
        self.permissions = permissions
        self.access = access
    }

    /// Whether Add People and New Room take email addresses: a full account whose identity server is chosen, may be
    /// used here, and has every term accepted.
    package var emailInvitations: Bool {
        offer.chosenServer != nil && terms == .accepted
    }

    /// Reads the row again: the server's permission, the selection and, once and when `readingSuggestion`, the
    /// suggestion (an anonymous read of the homeserver's `.well-known`, which Add People does not need).
    package func refresh(readingSuggestion: Bool = true) async {
        let route = await permissions.policy(trace: TraceID.random()).contactBinding
        guard case .member = access() else {
            publish(.notOffered)
            return
        }
        switch route {
        case .unknown:
            publish(.unknown)
            return
        case .unavailable:
            publish(.notOffered)
            return
        case .native, .accountManagement:
            break
        }
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await identity.session()
        } catch {
            publish(.unknown)
            return
        }
        let selection: IdentityServerSelection
        do throws(IdentityAccessFailure) {
            selection = try await session.selection()
        } catch {
            publish(.unknown)
            return
        }
        if readingSuggestion, suggestion == nil || suggestion.map(Self.retried) == true {
            suggestion = await session.recommendation(trace: TraceID.random())
        }
        let suggested: IdentityServerURL? = if case .server(let server) = suggestion { server } else { nil }
        let choice: IdentityServerChoice
        switch selection {
        case .notYetKnown:
            publish(.unknown)
            return
        case .unanswered: choice = .askWhenNeeded
        case .server(let server): choice = .server(server)
        case .disabled: choice = .none
        case .misconfigured: choice = .unusable
        }
        let terms: IdentityTermsState = choice.server == nil ? .noServer : await session.termsState(trace: TraceID.random())
        if terms != self.terms {
            self.terms = terms
            changed()
        }
        publish(.offered(choice, suggested: suggested == choice.server ? nil : suggested))
    }

    /// Puts the chosen server's missing terms to the user as `interaction` allows and records what they accepted.
    package func acceptTerms(interaction: IdentityInteraction) async -> IdentityServerChange {
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await identity.session()
        } catch {
            return .ownerUnavailable
        }
        do throws(IdentityAccessFailure) {
            try await session.acceptTerms(interaction: interaction, trace: TraceID.random())
        } catch {
            await refresh()
            return .refused(.terms(error))
        }
        await refresh()
        return .changed
    }

    /// Checks the server `text` names and, once it passed, makes it the account's identity server; an identity server
    /// asking for terms has them handled as `interaction` allows. A check whose task was cancelled meanwhile (the person
    /// chose None or another server while it ran) writes nothing: it answers `notRecorded`.
    package func use(_ text: String, interaction: IdentityInteraction) async -> IdentityServerChange {
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await identity.session()
        } catch {
            return .ownerUnavailable
        }
        let checked = await session.check(text, interaction: interaction, trace: TraceID.random())
        guard case .usable(let server, _) = checked else {
            if case .refused(let failure) = checked {
                return .refused(failure)
            }
            return .ownerUnavailable
        }
        guard !Task.isCancelled else {
            return .notRecorded
        }
        return await record(.use(server), in: session)
    }

    /// Turns the identity server off: `m.identity_server` becomes `"base_url": null`.
    package func turnOff() async -> IdentityServerChange {
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await identity.session()
        } catch {
            return .ownerUnavailable
        }
        return await record(.dontUse, in: session)
    }

    /// Writes `answer` and reads the row again.
    private func record(_ answer: IdentityServerAnswer, in session: IdentitySession) async -> IdentityServerChange {
        do throws(IdentityAccessFailure) {
            try await session.answer(answer, trace: TraceID.random())
        } catch {
            Log.ui.error("the identity server choice could not be recorded: \(cases: error)")
            return .notRecorded
        }
        await refresh()
        return .changed
    }

    /// Publishes `next` when it differs.
    private func publish(_ next: IdentityServerOffer) {
        guard next != offer else {
            return
        }
        offer = next
        changed()
    }

    /// Whether a suggestion read is worth repeating: only when `.well-known` could not be read.
    private static func retried(_ recommendation: IdentityServerRecommendation) -> Bool {
        if case .unavailable = recommendation { true } else { false }
    }
}

/// What the identity server row shows.
nonisolated package enum IdentityServerOffer: Sendable, Equatable {
    /// The row, with the account's choice and the server discovery suggests when it is not that one.
    case offered(IdentityServerChoice, suggested: IdentityServerURL?)
    /// No row: a guest, or a server that forbids binding addresses.
    case notOffered
    /// No row yet: the server's facts or the account data are not read.
    case unknown
}

extension IdentityServerOffer {
    /// The server in use, when the row offers one.
    package var chosenServer: IdentityServerURL? {
        if case .offered(let choice, _) = self { choice.server } else { nil }
    }
}

/// The account's identity server choice as the row shows it.
nonisolated package enum IdentityServerChoice: Sendable, Equatable {
    /// No choice yet: the first email or phone feature asks.
    case askWhenNeeded
    /// This server.
    case server(IdentityServerURL)
    /// None: every identity feature is off.
    case none
    /// `m.identity_server` names no usable server.
    case unusable

    /// The chosen server, if any.
    var server: IdentityServerURL? {
        if case .server(let server) = self { server } else { nil }
    }
}

/// How a change of the identity server ended.
nonisolated package enum IdentityServerChange: Sendable, Equatable {
    /// It was recorded in `m.identity_server`.
    case changed
    /// The server failed its check; nothing was written.
    case refused(IdentityServerCheckFailure)
    /// The account data could not be written.
    case notRecorded
    /// Another process owns the account now.
    case ownerUnavailable
}
