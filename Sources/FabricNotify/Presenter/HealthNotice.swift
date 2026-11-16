package import FabricCore

/// One health notice: the notification the agent shows per scope while the app is closed and delivery is degraded
/// (PN 1.10.3), under the identifier prefix `fab1.h.`, which no account's prefix `fab1.<AccountKey>.` can match.
///
/// Because the prefix is separate, an account's reconciler, the logout wipe and the prefix sweep never list or
/// remove a health notice, and `HealthNoticePlanner` alone manages them. Each notice carries its scope and problem
/// in its `HealthNoticeTag` (the presenter puts it into `userInfo`), so a recreated or rolled-back `agent.sqlite`
/// is corrected from the delivered list without re-alerting (PN 1.10.2).
///
/// ```swift
/// let notice = HealthNotice(scope: .account(key), problem: try HealthProblemCode("syncStalled"),
///                           text: .accountPaused(AccountLabel(user: me)))
/// try await presenter.add(try notice.request(renderer: renderer, alerting: .alert))
/// ```
package struct HealthNotice: Sendable, Equatable {
    /// Whose delivery is degraded.
    package let scope: HealthScope
    /// The problem, as the runtime's health model encodes it.
    package let problem: HealthProblemCode
    /// What the notice says.
    package let text: HealthText

    /// A notice from its parts.
    package init(scope: HealthScope, problem: HealthProblemCode, text: HealthText) {
        self.scope = scope
        self.problem = problem
        self.text = text
    }

    /// The tag the presenter stores with the notification.
    package var tag: HealthNoticeTag {
        HealthNoticeTag(scope: scope, problem: problem)
    }

    /// The presenter request: `alert` for a notice the user has not seen for this problem, `silent` for a
    /// replacement of a delivered notice whose problem changed (PN 1.10.2); shown at once unless `timing` delays it (the
    /// update notice of PN 1.4).
    package func request(
        renderer: NotificationTextRenderer, alerting: HealthNoticeAlerting, timing: PresentationTiming = .now
    ) throws(HealthNoticeError) -> PresenterRequest {
        let sound: NotificationSound
        let interruption: Interruption
        switch alerting {
        case .alert:
            sound = .standard
            interruption = .active
        case .silent:
            sound = .none
            interruption = .passive
        }
        return PresenterRequest(
            identifier: try NotificationIdentifier.health(scope), threadIdentifier: NotificationIdentifier.healthPrefix + "group",
            category: .health, content: renderer.render(text), sound: sound, interruption: interruption,
            activation: ActivationURL(.healthFix(scope)), relevance: .other, marker: .healthNotice(tag), timing: timing)
    }
}

/// Whether a health notice is added with a banner and sound.
package enum HealthNoticeAlerting: Sendable, Equatable {
    /// A new notice: banner and the default sound.
    case alert
    /// A replacement in place: quietly.
    case silent
}

/// Whose delivery a health notice is about (`health_notice.scope`, PN 1.10.2).
package enum HealthScope: Sendable, Hashable {
    /// The agent itself (`fab1.h.agent`).
    case agent
    /// One account (`fab1.h.<AccountKey>`).
    case account(AccountKey)

    /// The identifier field after `fab1.h.`.
    var field: String {
        switch self {
        case .agent: "agent"
        case .account(let key): key.rawValue
        }
    }

    /// Decodes the identifier field.
    init(field: String) throws(HealthNoticeError) {
        if field == "agent" {
            self = .agent
            return
        }
        do {
            self = .account(try AccountKey(field))
        } catch {
            throw .malformed
        }
    }
}

/// A problem code as the runtime's health model writes it (`health_notice.problem`): opaque to FabricNotify and
/// kept verbatim, so a code written by a newer build round-trips through an older one unchanged.
package struct HealthProblemCode: Sendable, Hashable {
    /// One to 64 ASCII letters, digits, dots, hyphens or underscores.
    package let rawValue: String

    /// Validates a code.
    package init(_ rawValue: String) throws(HealthNoticeError) {
        let bytes = Array(rawValue.utf8)
        guard (1...64).contains(bytes.count), bytes.allSatisfy(Self.isAllowed) else {
            throw .malformed
        }
        self.rawValue = rawValue
    }

    /// Whether a byte may appear in a code.
    private static func isAllowed(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: "_")
    }
}

/// The scope and problem a delivered health notice carries in `userInfo` (PN 1.10.2), so the delivered list alone
/// says what each notice is about.
package struct HealthNoticeTag: Sendable, Hashable {
    /// The scope.
    package let scope: HealthScope
    /// The problem.
    package let problem: HealthProblemCode

    /// A tag from its parts.
    package init(scope: HealthScope, problem: HealthProblemCode) {
        self.scope = scope
        self.problem = problem
    }

    /// The `userInfo` value: `<scope field>|<problem>`.
    package var encoded: String {
        "\(scope.field)|\(problem.rawValue)"
    }

    /// Decodes the `userInfo` value.
    package init(encoded: String) throws(HealthNoticeError) {
        let parts = encoded.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else {
            throw .malformed
        }
        scope = try HealthScope(field: parts[0])
        problem = try HealthProblemCode(parts[1])
    }
}

/// What a health notice says (PN 1.10.3), rendered by `NotificationTextRenderer`.
package enum HealthText: Sendable, Equatable {
    /// "Fabric can't deliver new messages for <account>. Open Fabric to fix this."
    case accountPaused(AccountLabel)
    /// "Fabric can't deliver new messages while it's closed. Open Fabric to fix this."
    case agentPaused
    /// "Fabric was updated. Open Fabric once to keep notifications working when it is closed." (PN 1.4: an agent that
    /// stopped for an update and whose successor did not start).
    case agentUpdated
}

/// Health-notice identifiers (`fab1.h.agent`, `fab1.h.<AccountKey>`).
extension NotificationIdentifier {
    /// The identifier of the health notice of `scope`.
    ///
    /// The text starts with `fab1.h.` and holds a fixed word or 32 hex digits, so the backbone's validation cannot
    /// refuse it; a refusal would be a broken invariant of this encoder and is reported as `malformed`.
    package static func health(_ scope: HealthScope) throws(HealthNoticeError) -> NotificationIdentifier {
        do {
            return try NotificationIdentifier(healthPrefix + scope.field)
        } catch {
            throw .malformed
        }
    }

    /// The scope a health-notice identifier names, `malformed` for every other identifier.
    package var healthScope: HealthScope {
        get throws(HealthNoticeError) {
            guard isHealthNotice else {
                throw .malformed
            }
            return try HealthScope(field: String(rawValue.dropFirst(Self.healthPrefix.count)))
        }
    }

    /// Whether the identifier is under the health prefix `fab1.h.`.
    package var isHealthNotice: Bool {
        rawValue.utf8.starts(with: Self.healthPrefix.utf8)
    }
}

/// Why a health-notice identifier, tag or problem code did not parse.
package enum HealthNoticeError: Error, Sendable, Equatable {
    /// Not of the health-notice format.
    case malformed
}
