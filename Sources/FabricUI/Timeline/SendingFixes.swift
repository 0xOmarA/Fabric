internal import FabricAPI
package import FabricCore
internal import FabricStore
internal import FabricStrings
package import FabricPresentation
internal import FabricSync
internal import FabricWork
package import Foundation

/// What an own message that did not leave offers to fix it (DESIGN 3.12.2, 3.12.3): the reason lines the fix menu opens
/// with, the one fix its failure line offers inline, and the menu's items. Each fix is offered only where its fact
/// holds: Try Again for the phases that list it, Send as File for a text message too long for the server, Learn More
/// only with an `http(s)` `info_uri`, Contact Administrator… only with a `mailto:` or `https:` `admin_contact`, Review
/// Devices… on a message the trust policy holds back once the people holding it are known, and Send Anyway on every
/// such message (accepting a changed identity always releases what it held, EI 1.18).
///
/// ```swift
/// let fixes = SendingFixes(echo, server: "example.org")
/// fixes?.inline     // .tryAgain for a send the server never answered
/// fixes?.actions    // [.tryAgain, .deleteUnsent, .copy]
/// ```
nonisolated package struct SendingFixes: Equatable {
    /// The fix menu's disabled lines: the full reason, then a second line where the table gives one.
    package let reasons: [String]
    /// The fix the failure line offers inline: Try Again where the row offers it, otherwise its first fix; nil where it
    /// offers neither.
    package let inline: TimelineRowAction?
    /// The menu's items after the reasons: the row's fixes, then Delete Message and Copy as the table lists them.
    package let actions: [TimelineRowAction]

    private var correction = false

    var inlineTitle: String? {
        correction && inline == .copy ? L10n.timelineCopyEdit() : inline?.title
    }

    var deleteTitle: String? {
        guard actions.contains(.deleteUnsent) else { return nil }
        return correction ? L10n.timelineDiscardEdit() : L10n.timelineFixDelete()
    }

    /// The fixes of `echo`, an own message of an account on `server`: nil while it is on its way or sent, except while
    /// it waits for a suspended account or was held after an hour without a connection. Both offer Delete Message while
    /// the queue can still take it back and Copy when possible. An offline-held send also offers Send Now.
    package init?(_ echo: OutgoingEchoItem, server: String, serverSupportAvailable: Bool = false) {
        if let act = echo.heldAct {
            if case .behind(let ahead) = act.wait {
                // A room act waiting behind something of its room not sent or done: it goes once that one does; Delete
                // takes it back, nothing of it having left.
                let reason = ahead == .message ? L10n.timelineReasonActWaitingBehindMessage() : L10n.timelineReasonActWaitingBehindAct()
                self.init(reasons: [reason], fixes: [], then: [.deleteUnsent])
                return
            }
            // A held room act: Try Again while it can still be done, then Delete (only while nothing of it can have left
            // is it "not done"; once it may have, Delete only takes it out of Fabric's queue, as the line says).
            let again: [TimelineRowAction] = act.standing == .stillPossible ? [.tryAgain] : []
            self.init(reasons: [HeldActWords.reason(of: act)], fixes: again, then: [.deleteUnsent])
            return
        }
        let copy: [TimelineRowAction] = echo.body == nil ? [] : [.copy]
        switch echo.phase {
        case .blocked(.contentTooLarge):
            if echo.kind == .edit {
                self.init(reasons: [L10n.composerEditTooLarge()], fixes: copy, then: [.deleteUnsent])
                return
            }
            let sendAsFile: [TimelineRowAction] = echo.kind == .message && echo.body != nil ? [.sendAsFile] : []
            self.init(reasons: [L10n.timelineReasonTooLong(server: server)], fixes: sendAsFile, then: [.deleteUnsent] + copy)
        case .blocked(.fileTooLarge(let limit)):
            let reason =
                limit > 0
                ? L10n.timelineReasonFileTooLargeSize(server: server, size: ByteCountFormatter.string(fromByteCount: limit, countStyle: .file))
                : L10n.timelineReasonFileTooLarge(server: server)
            self.init(reasons: [reason], fixes: [.chooseSmallerFile], then: [.deleteUnsent] + copy)
        case .blocked(.trustPolicy):
            // Send Anyway accepts a changed identity, so it is never the failure line's one-click fix.
            let review: [TimelineRowAction] = echo.heldBy.isEmpty ? [] : [.reviewDevices]
            self.init(reasons: [Self.held(by: echo.heldBy)], fixes: review, then: [.sendAnyway, .deleteUnsent])
        case .failed(.rejected(let code)):
            // Sending again cannot pass a refusal that judged the message itself (C-401); any other refusal, an
            // M_UNKNOWN or a code Fabric does not know, may pass on a retry and keeps Try Again first (owner row A17).
            let retry: [TimelineRowAction] = Self.refusalIsDefinitive(code) ? [] : [.tryAgain]
            self.init(reasons: [Self.refusalReason(code)], fixes: retry, then: [.deleteUnsent] + copy)
        case .failed(.userLimited(let limit)):
            let raisable = limit.upgrade == .raisable ? [L10n.timelineReasonUserLimitRaisable()] : []
            let learnMore: [TimelineRowAction] = Self.learnMoreURL(of: echo) == nil ? [] : [.learnMore]
            self.init(reasons: [L10n.timelineReasonUserLimit(server: server)] + raisable, fixes: learnMore + [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.resourceLimited(let limit)):
            let contact = Self.administratorURL(of: echo)
            let named = contact == nil ? limit.adminContact.map { [L10n.timelineReasonAdministrator(contact: $0)] } ?? [] : []
            let administrator: [TimelineRowAction] =
                if contact != nil { [.contactAdministrator] } else if serverSupportAvailable { [.contactServerSupport] } else { [] }
            self.init(
                reasons: [L10n.timelineReasonResourceLimit(server: server)] + named, fixes: administrator + [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.noAnswer):
            self.init(reasons: [L10n.timelineReasonNoAnswer()], fixes: [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.serverNotAnswering):
            self.init(reasons: [L10n.timelineReasonServerNotAnswering()], fixes: [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.identityUnconfirmed):
            self.init(reasons: [L10n.timelineReasonIdentityUnconfirmed()], fixes: [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.encryptionUnsupported):
            self.init(reasons: [L10n.timelineReasonEncryption()], fixes: [], then: [.deleteUnsent] + copy)
        case .failed(.keptUnencrypted):
            // Held while turning encryption on failed, then kept unencrypted (DC 9.4): it goes only if the person sends it,
            // asked first whether to send it unencrypted.
            self.init(reasons: [L10n.timelineNotSentKeptUnencrypted()], fixes: [.sendUnencrypted], then: [.deleteUnsent] + copy)
        case .failed(.couldNotEncrypt):
            self.init(reasons: [L10n.timelineNotSentCouldNotEncrypt()], fixes: [.tryAgain], then: [.deleteUnsent] + copy)
        case .failed(.notJoined), .failed(.targetGone):
            self.init(reasons: [L10n.timelineReasonLeft()], fixes: [], then: [.deleteUnsent] + copy)
        case .failed(.attachmentUnreadable):
            self.init(reasons: [L10n.timelineReasonUnreadable()], fixes: [.tryAgain], then: [.deleteUnsent])
        case .failed(.localFault):
            self.init(reasons: [L10n.timelineReasonLocalFault()], fixes: [.tryAgain], then: [.deleteUnsent])
        case .queued, .waiting, .uploading, .sending:
            let delete: [TimelineRowAction] = echo.withdrawal == .possible ? [.deleteUnsent] : []
            switch echo.queue {
            case .parked(.accountRestricted):
                self.init(reasons: [L10n.timelineReasonSuspended(server: server)], fixes: [], then: delete + copy)
            case .parked(.noConnection):
                // Held after an hour without a connection: it goes only if the person sends it now.
                // Delete is offered only while the cancel would be honoured: a send that may have left is never
                // removed silently (`OutgoingWithdrawal`, the transmission marker).
                let reason = echo.writtenInOlderVersion ? L10n.timelineReasonOlderVersion() : L10n.timelineReasonNoConnection()
                self.init(reasons: [reason], fixes: [.sendNow], then: delete + copy)
            default:
                return nil
            }
        case .withdrawn:
            guard case .notice(let title, let text) = SendingState(echo) else {
                return nil
            }
            self.init(reasons: [title, text], fixes: [.dismissNotice], then: [])
        case .sent:
            return nil
        }
    }

    /// Whether the server's refusal judged the message itself, so the same send can never pass: not allowed here, too
    /// large, or malformed. Unknown and unrecognized codes are not definitive.
    static func refusalIsDefinitive(_ code: ErrorCode) -> Bool {
        switch MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code) {
        case .forbidden, .guestAccessForbidden, .tooLarge, .badJson, .notJson, .invalidParam, .missingParam, .unsupportedRoomVersion: true
        default: false
        }
    }

    /// The same localized explanation belongs on the failure line and in its native menu.
    static func refusalReason(_ code: ErrorCode) -> String {
        let kind = MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code)
        return RoomAdminCopy.failure(.connection(.refused(kind)))
    }

    /// Fixes from their reasons, the row's own fixes and the items after them.
    private init(reasons: [String], fixes: [TimelineRowAction], then trailing: [TimelineRowAction]) {
        self.reasons = reasons
        inline = fixes.contains(.tryAgain) ? .tryAgain : fixes.first
        actions = fixes + trailing
    }

    /// The fixes of a reaction, edit or deletion held for want of a connection, as the message it belongs to offers them
    /// (DESIGN 3.12.3): Send Now, then Delete while the cancel would be honoured.
    init(held relation: HeldRelation) {
        let reason: String =
            switch (relation.kind, relation.writtenInOlderVersion) {
            case (_, true): L10n.timelineReasonOlderVersion()
            case (.reaction, false): L10n.timelineReasonReactionNoConnection()
            case (.edit, false): L10n.timelineReasonEditNoConnection()
            case (.deletion, false): L10n.timelineReasonDeletionNoConnection()
            }
        self.init(reasons: [reason], fixes: [.sendNow], then: relation.withdrawal == .possible ? [.deleteUnsent] : [])
    }

    /// The fixes of `item`: an echo row's, with the server of the account its placement names, or those of the held
    /// reaction, edit or deletion of a message row; nil for any other row.
    package static func of(_ item: TimelineItem, serverSupportAvailable: Bool = false) -> SendingFixes? {
        if case .held(let relation) = heldRelation(of: item) {
            return SendingFixes(held: relation)
        }
        guard case .outgoing(let echo) = item.content else {
            return nil
        }
        var fixes = SendingFixes(
            echo, server: item.placement.ownSender?.user.server.rawValue ?? "", serverSupportAvailable: serverSupportAvailable)
        fixes?.correction = echo.kind == .edit
        return fixes
    }

    /// The failure line's words of a message row whose reaction, edit or deletion is held for want of a connection
    /// (DESIGN 3.12.3), as an unsent message's are; nil for any other row.
    package static func heldWords(of item: TimelineItem) -> String? {
        guard case .held(let relation) = heldRelation(of: item) else {
            return nil
        }
        return switch (relation.kind, relation.writtenInOlderVersion) {
        case (.reaction, false): L10n.timelineReactionNotSentNoConnection()
        case (.edit, false): L10n.timelineEditNotSentNoConnection()
        case (.deletion, false): L10n.timelineDeletionNotSentNoConnection()
        case (.reaction, true): L10n.timelineReactionNotSentOlderVersion()
        case (.edit, true): L10n.timelineEditNotSentOlderVersion()
        case (.deletion, true): L10n.timelineDeletionNotSentOlderVersion()
        }
    }

    /// The title of `action` on `item`'s row: Delete for what drops a held reaction, edit, deletion or room act, which is
    /// no message; the action's own title otherwise.
    package static func title(of action: TimelineRowAction, on item: TimelineItem) -> String {
        if case .outgoing(let echo) = item.content, echo.kind == .edit {
            if action == .copy { return L10n.timelineCopyEdit() }
            if action == .deleteUnsent { return L10n.timelineDiscardEdit() }
        }
        guard action == .deleteUnsent else {
            return action.title
        }
        if heldWords(of: item) != nil {
            return L10n.timelineFixDropHeld()
        }
        if case .outgoing(let echo) = item.content, echo.heldAct != nil {
            return L10n.timelineFixDropHeld()
        }
        return action.title
    }

    /// The transaction a fix of `item` acts on: the echo's own, or its message's held reaction, edit or deletion's.
    package static func transaction(of item: TimelineItem) -> TransactionId? {
        if case .held(let relation) = heldRelation(of: item) {
            return relation.transaction
        }
        guard case .outgoing(let echo) = item.content else {
            return nil
        }
        return echo.transaction
    }

    /// The held relation a message row carries; none on an echo or a row without a header.
    private static func heldRelation(of item: TimelineItem) -> HeldRelationMark {
        if case .outgoing = item.content {
            return .none
        }
        return TimelineRowHeader.header(of: item.content)?.heldRelation ?? .none
    }

    /// The bytes Send as File sends for a text message too long for the server: its text, as UTF-8; nil for an echo
    /// without text.
    package static func fileBytes(of echo: OutgoingEchoItem) -> Data? {
        echo.body.map { Data($0.revealForDisplay().utf8) }
    }

    /// The page an account-limit refusal points to (`info_uri`, `http` or `https` only).
    package static func learnMoreURL(of echo: OutgoingEchoItem) -> URL? {
        guard case .failed(.userLimited(let limit)) = echo.phase, case .page(let url) = limit.info else {
            return nil
        }
        return url
    }

    /// Looks for a published server support route only when the refusal provides no usable administrator URI.
    package static func canUseServerSupport(_ echo: OutgoingEchoItem) -> Bool {
        if case .failed(.resourceLimited) = echo.phase {
            return administratorURL(of: echo) == nil
        }
        return false
    }

    /// The administrator a resource-limit refusal names, when it is a `mailto:` or `https:` address Fabric can open.
    package static func administratorURL(of echo: OutgoingEchoItem) -> URL? {
        guard case .failed(.resourceLimited(let limit)) = echo.phase, let contact = limit.adminContact?.revealForDisplay(),
            let url = URL(string: contact.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
            scheme == "mailto" || (scheme == "https" && url.host?.isEmpty == false)
        else {
            return nil
        }
        return url
    }

    /// The reason line of a message the trust policy paused for `people`.
    private static func held(by people: [UserText]) -> String {
        switch people.count {
        case 0: L10n.timelineReasonIdentityChangedUnknown()
        case 1: L10n.timelineReasonIdentityChangedOne(person: people[0])
        case 2: L10n.timelineReasonIdentityChangedTwo(first: people[0], second: people[1])
        default: L10n.timelineReasonIdentityChangedMany(count: people.count)
        }
    }
}
