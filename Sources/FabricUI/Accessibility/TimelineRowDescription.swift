package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricE2EE
internal import FabricStrings
internal import FabricTextLayout
internal import FabricWork
package import FabricSync
package import Foundation

/// What VoiceOver reads for one timeline row and which actions it offers (ES 1.8.9, C102).
///
/// One element per row: the label is "sender, time, reply context, text, edited, reactions, thread", where a rich reply's
/// context is the words its row shows ("replied to Ava Chen" and the quote's line, DESIGN.md C52), and the text is the
/// accessibility projection of the message (structure words, spoilers announced as hidden) or the row's one-line
/// summary; the actions are the ones the context menu and the hover bar offer for the same row, so no action is
/// hover-only. Labels are built only when an assistive application asks, so a timeline nobody listens to never
/// projects text.
///
/// ```swift
/// let description = TimelineRowDescription(item: item, context: context)
/// row.setAccessibilityLabel(description.label)
/// ```
package struct TimelineRowDescription {
    /// The label.
    package let label: String
    /// The actions, in menu order.
    package let actions: [TimelineRowAction]

    /// The description of `item` in `context`, its spoilers read as `spoilers` says (revealed only once the person
    /// revealed every spoiler of the message).
    package init(item: TimelineItem, context: TimelineRowContext, spoilers: SpoilerSpeech = .hidden) {
        label = Self.label(of: item, context: context, spoilers: spoilers)
        actions = TimelineRowAction.available(for: item, in: context)
    }

    /// The failure line of an unsent message as VoiceOver hears it, one element (DESIGN 3.12.5): "Not delivered" or "Not
    /// sent", then the reason sentence, as in "Not delivered, Your server didn't respond, so this message wasn't sent.";
    /// nil for a row without a failure line. A cancelled upload's notice is heard the same way: its title, then its
    /// explanation.
    package static func failureLineLabel(of item: TimelineItem) -> String? {
        if let held = heldLabel(of: item) {
            return held
        }
        guard case .outgoing(let echo) = item.content else {
            return nil
        }
        if case .notice(let title, let text) = SendingState(echo) {
            return title + " " + text
        }
        guard case .failure(let words) = SendingState(echo) else {
            return nil
        }
        let head = words.hasPrefix(L10n.timelineNotSent()) ? L10n.timelineNotSent() : L10n.timelineNotDelivered()
        let reason = SendingFixes.of(item)?.reasons.joined(separator: " ") ?? ""
        return reason.isEmpty ? head : head + ", " + reason
    }

    /// What VoiceOver hears of a send held for want of a connection (DESIGN 3.12.3), an unsent message's or a message's
    /// held reaction, edit or deletion: the line's sentences, then the fix menu's reason ("Not sent. There was no
    /// connection for over an hour. Fabric held this message. It goes only if you choose Send Now."); nil otherwise.
    static func heldLabel(of item: TimelineItem) -> String? {
        let words: String
        if let held = SendingFixes.heldWords(of: item) {
            words = held
        } else if case .outgoing(let echo) = item.content, case .parked(.noConnection) = echo.queue, case .failure(let line) = SendingState(echo) {
            words = line
        } else {
            return nil
        }
        let reason = SendingFixes.of(item)?.reasons.joined(separator: " ") ?? ""
        return reason.isEmpty ? words : words + " " + reason
    }

    /// The words structure and spoilers are announced with.
    package static var vocabulary: ProjectionVocabulary {
        ProjectionVocabulary(
            spoiler: L10n.a11ySpoiler(), hiddenSpoiler: L10n.a11yHiddenSpoiler(), quote: L10n.a11yQuote(), codeBlock: L10n.a11yCodeBlock(),
            listItem: L10n.a11yListItem())
    }

    /// The label of `item`.
    private static func label(of item: TimelineItem, context: TimelineRowContext, spoilers: SpoilerSpeech) -> String {
        if case .outgoing(let echo) = item.content {
            return echoLabel(of: item, echo: echo, context: context)
        }
        if case .daySeparator(let separator) = item.content {
            return DayDividerLabel.text(of: separator, today: context.today, locale: context.locale)
        }
        guard let header = TimelineRowHeader.header(of: item.content) else {
            return TimelineText.summary(of: item.content, context: context)
        }
        var parts = [SenderText.text(of: header.senderLabel).revealForDisplay(), header.time]
        if case .to(let quote) = item.content.reply {
            // The words the context and the quote show, the quote's line read even where the original is the row above
            // and the line is not drawn, so a VoiceOver user hears what is answered.
            let words = ReplyQuoteText.of(quote, context: context)
            parts.append(words.context)
            parts.append(words.line)
        }
        parts.append(text(of: item.content, context: context, spoilers: spoilers))
        // The line under the newest message from before this Mac, as drawn; its fix is the row's Encryption Settings….
        if let history = context.historyKeys, history.row == item.id {
            parts.append(history.words)
        }
        // The name row's shield in words: VoiceOver hears the warning a sighted user sees (DESIGN 3.8.3). A collapsed
        // row's own text already says it.
        if case .fromUnverifiedDevice = item.content {
        } else if let warning = authenticityWarning(of: header) {
            parts.append(warning)
        }
        switch header.edit {
        case .edited, .editNotDecrypted: parts.append(L10n.a11yEdited())
        case .unedited: break
        }
        // Who reacted with each reaction, as the pills' tooltips say it (C49): "Alice reacted with Red Heart; 3 people
        // reacted with Thumbs Up".
        let reactions = header.reactions.map { ReactionWords.whoReacted($0, locale: context.locale) }
        if let first = reactions.first {
            parts.append(reactions.dropFirst().reduce(first) { L10n.a11yReactionsJoined(first: $0, rest: $1) })
        }
        if case .root(let replies, _) = header.thread {
            let count = Int(clamping: replies.shownCount)
            parts.append(count == 1 ? L10n.a11yThreadRepliesOne() : L10n.a11yThreadReplies(count: count))
        }
        if let held = heldLabel(of: item) {
            parts.append(held)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// An echo's label: the account's name, the time the timeline first showed it, its text, and its state at the end
    /// (DESIGN 3.12.5): "sending" after 2 s, the waiting reason, the suspension's sentence, or "not delivered" or "not
    /// sent" with the reason sentence, so a failure is never shown by colour and a glyph alone.
    private static func echoLabel(of item: TimelineItem, echo: OutgoingEchoItem, context: TimelineRowContext) -> String {
        let sender = item.placement.ownSender.map { SenderText.text(of: $0.label).revealForDisplay() } ?? L10n.timelineYou()
        var parts = [sender, echo.stamp?.time ?? "", TimelineText.summary(of: item.content, context: context)]
        if let state = echoState(of: item, echo: echo) {
            parts.append(state)
        }
        if case .tooLate = echo.deleteRefused {
            parts.append(L10n.timelineDeleteRefused())
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The state an echo's label ends with, or nil while it shows none (its first 2 s, or sent).
    private static func echoState(of item: TimelineItem, echo: OutgoingEchoItem) -> String? {
        let fixes = SendingFixes.of(item)
        switch SendingState(echo) {
        case .quiet:
            return nil
        case .notice(let title, let text):
            return title + " " + text
        case .failure(let words):
            if let held = heldLabel(of: item) {
                return held
            }
            let reason = fixes?.reasons.joined(separator: " ") ?? words
            return words.hasPrefix(L10n.timelineNotSent()) ? L10n.a11yNotSent(reason: reason) : L10n.a11yNotDelivered(reason: reason)
        case .status(let words):
            if case .parked(.accountRestricted) = echo.queue, let reason = fixes?.reasons.first {
                return reason
            }
            if case .behindHeld = echo.queue {
                return words
            }
            if case .slowedByServer = echo.queue {
                switch echo.phase {
                case .queued, .sending, .uploading, .waiting: return L10n.a11ySendingSlowed()
                case .sent, .blocked, .failed, .withdrawn: return nil
                }
            }
            switch echo.phase {
            case .queued, .sending, .uploading, .waiting(.targetSent): return L10n.a11ySending()
            case .waiting: return words
            case .sent, .blocked, .failed, .withdrawn: return nil
            }
        }
    }

    /// The words of the shield the name row draws for `header`'s authenticity (`TimelineRowLines.shield`), or nil where
    /// it draws none.
    package static func authenticityWarning(of header: EventHeader) -> String? {
        let name = SenderText.text(of: header.senderLabel)
        switch header.authenticity {
        case .sentInClear(.message): return L10n.timelineNotEncryptedMessage()
        case .sentInClear(.ignoredEdit): return L10n.timelineNotEncryptedEdit()
        case .notEncrypted, .decrypted(.verified), .decrypted(.sharedByInviter): return nil
        case .decrypted(.crossSignedUnverifiedUser): return L10n.a11yAuthenticityUnverifiedIdentity(name: name)
        case .decrypted(.identitylessDevice): return L10n.a11yAuthenticityIdentityless(name: name)
        case .decrypted(.notCrossSigned): return L10n.a11yAuthenticityUnverifiedDevice(name: name)
        case .decrypted(.unauthenticatedSource): return L10n.a11yAuthenticityUnconfirmedKey()
        case .decrypted(.deletedDevice): return L10n.a11yAuthenticityDeletedDevice()
        case .decrypted(.otherUsersDevice(let owner)): return L10n.a11yAuthenticityOtherUsersDevice(owner: UserText(owner.rawValue))
        case .decrypted(.senderIdentityChanged): return L10n.a11yAuthenticityIdentityChanged(name: name)
        }
    }

    /// The text part of a row with a header: a message's accessibility projection, a location's description and
    /// position as its card shows them (`LocationCard.spoken`), otherwise its summary.
    private static func text(of content: TimelineItemContent, context: TimelineRowContext, spoilers: SpoilerSpeech) -> String {
        if case .location(let location) = content {
            return LocationCard.spoken(location, locale: context.locale)
        }
        if case .poll(let poll) = content {
            return PollCard(item: poll, voting: PollCard.voting(of: poll, context: context), locale: context.locale).spoken
        }
        guard case .message(let message) = content else {
            return TimelineText.summary(of: content, context: context)
        }
        // A formula reads as drawn (DESIGN C41): its source when typeset, the fallback the row draws when it cannot be.
        return PlainProjection.text(
            of: message.document, for: .accessibility(vocabulary.reading(spoilers)), names: context.names, maths: .asDrawn(DrawnMaths())
        ).revealForDisplay()
    }
}

/// What a row's description depends on besides the item: history-request state, freshness, names and locale.
nonisolated package struct TimelineRowContext: Equatable {
    /// The model's backward history request, which fills the gap at the window's top.
    package let backward: PaginationActivity
    /// The timeline's own requests for gaps inside the window, by gap.
    package let gaps: [HistoryGap: PaginationActivity]
    /// The account's stream freshness (gap rows offline).
    package let freshness: StreamFreshness
    /// The names pills read as.
    package let names: any MentionNameLookup
    /// The locale lists are joined in.
    package let locale: Locale
    /// What the account may do: the rows offer only the actions it allows (ES 1.4.7).
    package let capabilities: AccountCapabilities
    /// What the account may do in the room under its power rules (DC 9.7): the rows offer the actions those rules
    /// decide only once they allow them.
    package let room: RowRoomCapabilities
    /// Whether Forward… has a conversation to send to: the rows leave it out once none qualifies (DESIGN.md 3.8.5).
    package let forwarding: ForwardReach
    /// The timeline the rows are in: in a thread's view Reply in Thread answers within that thread on every row
    /// (`ThreadReplyRule`).
    package let thread: ThreadSelection
    /// The current local day, which day dividers name "Today" and "Yesterday" from (DESIGN C45).
    package let today: TranscriptToday
    /// The conversation intro's facts, which the row at the top of history shows (DESIGN 3.8.1).
    package let intro: TranscriptIntroState
    /// The row of the call under way in the conversation, which draws Slack's live call row (its mint tint and the LIVE
    /// badge, `huddles/038`); nil while no call of the account rings, connects or runs here.
    package let liveCall: TimelineRowID?
    /// The presence of a one-to-one conversation's person, which the intro marks after their name (C29); nil while
    /// they are offline, their presence is unknown or the conversation is not one-to-one.
    package let introPresence: PresenceMark?
    /// What the account has that could bring an unreadable message's key, which its row names (`UndecryptableText`).
    package let remedies: UndecryptableRemedies
    /// The row under which the conversation says once what may bring the keys of messages from before this Mac signed
    /// in, with that fix; nil where no such message is shown or the account has no fix for them.
    package let historyKeys: HistoryKeysLine?
    /// The room the rows are in, whose ID a message's link carries: Copy Link is offered only when it and the row's event
    /// ID are ones a link may carry (`Permalink.linkable`); nil where the rows' room is not known (lists that copy no
    /// links), where the event ID alone decides.
    package let linkedRoom: RoomId?

    /// A context from its parts; a full account's unless `capabilities` says otherwise, with the room's power rules
    /// not read unless `room` gives them, Forward…'s destinations not read unless `forwarding` gives them, in the main timeline unless `thread` says otherwise, with the day not known
    /// unless `today` gives it.
    package init(
        backward: PaginationActivity, gaps: [HistoryGap: PaginationActivity] = [:], freshness: StreamFreshness, names: any MentionNameLookup,
        locale: Locale, capabilities: AccountCapabilities = .member, room: RowRoomCapabilities = .notRead, forwarding: ForwardReach = .unknown,
        thread: ThreadSelection = .main,
        today: TranscriptToday = .unknown, intro: TranscriptIntroState = .unknown, liveCall: TimelineRowID? = nil,
        introPresence: PresenceMark? = nil, remedies: UndecryptableRemedies = .unknown, historyKeys: HistoryKeysLine? = nil,
        linkedRoom: RoomId? = nil
    ) {
        self.historyKeys = historyKeys
        self.linkedRoom = linkedRoom
        self.remedies = remedies
        self.intro = intro
        self.liveCall = liveCall
        self.introPresence = introPresence
        self.capabilities = capabilities
        self.room = room
        self.forwarding = forwarding
        self.thread = thread
        self.today = today
        self.backward = backward
        self.gaps = gaps
        self.freshness = freshness
        self.names = names
        self.locale = locale
    }

    /// Whether `other` offers every row the same actions: the same account capabilities, room power rules, Forward…
    /// destinations and timeline.
    package func offersSameActions(as other: TimelineRowContext) -> Bool {
        capabilities == other.capabilities && room == other.room && forwarding == other.forwarding && thread == other.thread
            && linkedRoom == other.linkedRoom
    }

    /// The history request that concerns `gap`: the timeline's own for a gap inside the window, else the model's.
    package func activity(of gap: HistoryGap) -> PaginationActivity {
        gaps[gap] ?? backward
    }

    /// Two contexts are equal when what gap rows show is: requests and freshness (names and locale are fixed per
    /// window).
    package static func == (lhs: TimelineRowContext, rhs: TimelineRowContext) -> Bool {
        guard lhs.freshness == rhs.freshness, lhs.capabilities == rhs.capabilities, lhs.room == rhs.room, lhs.forwarding == rhs.forwarding,
            lhs.thread == rhs.thread, lhs.today == rhs.today, lhs.intro == rhs.intro,
            lhs.liveCall == rhs.liveCall,
            lhs.introPresence == rhs.introPresence,
            lhs.remedies == rhs.remedies,
            lhs.historyKeys == rhs.historyKeys,
            lhs.linkedRoom == rhs.linkedRoom,
            same(lhs.backward, rhs.backward),
            lhs.gaps.count == rhs.gaps.count
        else {
            return false
        }
        return lhs.gaps.allSatisfy { gap, activity in rhs.gaps[gap].map { same(activity, $0) } ?? false }
    }

    /// Whether two history requests show the same, compared case by case (presentation's own conformance is main-actor
    /// isolated, and a context is compared wherever rows are described).
    private static func same(_ lhs: PaginationActivity, _ rhs: PaginationActivity) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle): true
        case (.loading(let left), .loading(let right)): left == right
        case (.failing(let left, let leftFailure), .failing(let right, let rightFailure)): left == right && leftFailure == rightFailure
        case (.unavailable(let left), .unavailable(let right)): left == right
        case (.idle, _), (.loading, _), (.failing, _), (.unavailable, _): false
        }
    }
}

/// An action on a timeline row: in the context menu, the hover bar, the keyboard commands and the row's accessibility
/// actions alike (ES 1.8.5, 1.8.9).
nonisolated package enum TimelineRowAction: Sendable, Hashable, CaseIterable {
    /// Reply to the message.
    case reply
    /// React to the message.
    case react
    /// Show everyone who reacted to the message, with every reaction (View reactions, owner report R3; DESIGN.md C66).
    case viewReactions
    /// Reply in the message's thread.
    case replyInThread
    /// Edit an own message.
    case edit
    /// Copy the message's text.
    case copy
    /// Copy a link to the event.
    case copyLink
    /// Send a copy of the message to a conversation the user chooses (Forward…, DESIGN.md 3.8.5).
    case forward
    /// Add the event to the room's pinned messages (Pin to Conversation, DESIGN.md 3.8.5).
    case pin
    /// Take the event off the room's pinned messages (Unpin from Conversation, DESIGN.md 3.8.5).
    case unpin
    /// Delete (redact) an own event.
    case delete
    /// Show the event's source.
    case viewSource
    /// Report another person's event to the server's administrators (`POST /rooms/{roomId}/report/{eventId}`).
    case report
    /// Load the history a gap row stands for.
    case loadMissing
    /// Send an unsent message again (Try Again, DESIGN 3.12.3).
    case tryAgain
    /// Send a message held after an hour without a connection (Send Now, DESIGN 3.12.3): the same route as Try Again.
    case sendNow
    /// Send a text message the server found too long as a text file (DESIGN 3.12.2).
    case sendAsFile
    /// Open the page an account-limit refusal points to (DESIGN 3.12.2).
    case learnMore
    /// Write to the administrator a resource-limit refusal names (DESIGN 3.12.2).
    case contactAdministrator
    /// Show the people whose changed identity holds a message back, so the user can verify them (DESIGN 3.12.2, C69).
    case reviewDevices
    /// Accept the changed identities that hold a message back, which sends it (DESIGN 3.12.2, EI 1.18).
    case sendAnyway
    /// Remove a message that never left this Mac (Delete Message, DESIGN 3.12.3).
    case deleteUnsent
    /// Show a message collapsed because a device its sender has not cross-signed sent it (`UnverifiedDeviceHold`).
    case showMessage
    /// Open Settings › Privacy & Security, where verifying this Mac or entering the recovery key may bring the key of a
    /// message this Mac cannot decrypt (`UndecryptableText.fix`).
    case openEncryptionSettings
    /// Show why a message this Mac cannot decrypt cannot be read, and its one fix (Why?, DESIGN 3.8.3): a popover over the
    /// row's link.
    case explainUnreadable
    /// Restore from Recovery Key…: the Enter Recovery Key sheet over the window it was pressed in, which restores the key
    /// backup's keys here (an unreadable message's fix; the lead's decision of 2026-11-18: a control of one name does one
    /// thing wherever it stands).
    case restoreFromRecoveryKey
    /// Import Keys…: the Import Keys sheet over the window, for a key file exported on another device.
    case importKeys
    /// Set Up Recovery…: the Set Up Recovery sheet over the window, so the next Mac can restore its history.
    case setUpRecovery
    /// Verify This Mac…: Settings › Privacy & Security's verification of this Mac, as the foot's Verify… runs it.
    case verifyThisMac
    /// Save a picture's, video's, audio's or file's original to a place the user chooses (Save to File…, DESIGN C42).
    case saveToFile
    /// Open a picture, video, audio or file in its viewer, as a double click or Space on the selected row does: the
    /// action VoiceOver offers for it, and the press of its message (`TimelineMessageElement`).
    case open
    /// Stop a picture's, video's, audio's or file's upload before its message is sent, and remove the message (Cancel
    /// Upload, DESIGN 3.11.8).
    case cancelUpload
    /// Remove the notice of an upload cancelled after its file reached the server, for good (DESIGN 3.11.8).
    case dismissNotice
    /// Show a received location's place in the Maps app (Open in Maps, DESIGN C42), only when chosen.
    case openInMaps
    /// End a poll for everyone, after the alert "End this poll?" (End Poll…, DESIGN C44): its sender's, or a member's
    /// whose power may remove other people's messages (MSC3381).
    case endPoll
    /// List who voted for each answer of a poll and who has not (Poll Details, DESIGN C44), on a poll showing its
    /// results: it reads the store and sends nothing.
    case pollDetails

    /// The action's name as menus and VoiceOver show it.
    package var title: String {
        switch self {
        case .reply: L10n.actionReply()
        case .react: L10n.actionReact()
        case .viewReactions: L10n.actionViewReactions()
        case .replyInThread: L10n.actionReplyInThread()
        case .edit: L10n.actionEdit()
        case .copy: L10n.actionCopy()
        case .copyLink: L10n.actionCopyLink()
        case .forward: L10n.actionsMenuForward()
        case .pin: L10n.actionsMenuPin()
        case .unpin: L10n.actionsMenuUnpin()
        case .delete: L10n.actionDelete()
        case .viewSource: L10n.actionViewSource()
        case .report: L10n.messageMenuReport()
        case .loadMissing: L10n.timelineGapLoad()
        case .tryAgain: L10n.timelineFixTryAgain()
        case .sendNow: L10n.timelineFixSendNow()
        case .sendAsFile: L10n.timelineFixSendAsFile()
        case .learnMore: L10n.timelineFixLearnMore()
        case .contactAdministrator: L10n.timelineFixContactAdministrator()
        case .reviewDevices: L10n.timelineFixReviewDevices()
        case .sendAnyway: L10n.timelineFixSendAnyway()
        case .deleteUnsent: L10n.timelineFixDeleteMessage()
        case .showMessage: L10n.timelineShowMessage()
        case .openEncryptionSettings: L10n.timelineEncryptionSettings()
        case .explainUnreadable: L10n.timelineUndecryptableWhy()
        case .restoreFromRecoveryKey: L10n.timelineRestoreFromRecoveryKey()
        case .importKeys: L10n.timelineImportKeys()
        case .setUpRecovery: L10n.timelineSetUpRecovery()
        case .verifyThisMac: L10n.timelineVerifyThisMac()
        case .saveToFile: L10n.actionSaveToFile()
        case .open: L10n.actionOpen()
        case .cancelUpload: L10n.actionCancelUpload()
        case .dismissNotice: L10n.timelineFixDismiss()
        case .openInMaps: L10n.actionOpenInMaps()
        case .endPoll: L10n.actionEndPoll()
        case .pollDetails: L10n.actionPollDetails()
        }
    }

    /// `available(for:capabilities:room:forwarding:thread:)` with the parts of `context`.
    package static func available(for item: TimelineItem, in context: TimelineRowContext) -> [TimelineRowAction] {
        let actions = available(
            for: item, capabilities: context.capabilities, room: context.room, forwarding: context.forwarding, thread: context.thread,
            linkedRoom: context.linkedRoom)
        guard case .undecryptable(_, let reason) = item.content, UndecryptableText.fix(of: reason, remedies: context.remedies) == nil else {
            return actions
        }
        // Encryption Settings… only where the account has the fix.
        return actions.filter { $0 != .openEncryptionSettings }
    }

    /// The actions a row offers to an account of `capabilities` in a room of `room`: those of `available(for:)` that the
    /// account may take in this room (ES 1.4.7: a guest's message menu leaves out what it is not offered, such as Delete
    /// on a server before v1.18, and on a server before v1.2 reactions everywhere and Reply, Reply in Thread and Edit in
    /// an encrypted room; N03) and that the room's power rules allow (DC 9.7: Delete only once the account may redact its
    /// own events, `redaction.yaml`; while the rules are not known it is left out). While the room's encryption is not
    /// known, the items that open the composer stay, as the composer does (DESIGN 3.8.5). Reply in Thread follows
    /// `ThreadReplyRule` in the main timeline, withheld on an event that relates to another, and is absent from every row
    /// of a thread's view, where every message already belongs to the thread and Reply answers within it (3.8.5). Forward…
    /// is left out once `forwarding` says no conversation qualifies (3.8.5), and offered while that is not known. Copy Link
    /// is left out for an event, or a room (`linkedRoom`), whose ID a server chose outside the identifier grammar, which
    /// has no link (`Permalink.linkable`; the owner's rule of 2026-11-17).
    package static func available(
        for item: TimelineItem, capabilities: AccountCapabilities, room: RowRoomCapabilities, forwarding: ForwardReach = .unknown,
        thread: ThreadSelection = .main, linkedRoom: RoomId? = nil
    ) -> [TimelineRowAction] {
        everyAction(for: item).filter { action in
            guard action != .copyLink || hasLink(item, in: linkedRoom) else {
                return false
            }
            guard action != .replyInThread || (thread == .main && threadReply(on: item, in: thread) != .withheld) else {
                return false
            }
            guard action != .forward || forwarding != .unreachable else {
                return false
            }
            let account =
                switch action.reach {
                case .account(let taken): capabilities.availability(of: taken, in: room.encryption) != .needsFullAccount
                case .local: true
                }
            let own = TimelineRowHeader.header(of: item.content)?.authorship == .own
            let roomAllows =
                switch action {
                case .delete: room.allowsDeletion(ofOwn: own)
                case .endPoll: room.allowsEndingPoll(ofOwn: own)
                default: room.allows(action)
                }
            return account && roomAllows
        }
    }

    /// What Reply in Thread does on `item` in the timeline `thread` (`ThreadReplyRule`); withheld on a row that shows no
    /// stored event.
    package static func threadReply(on item: TimelineItem, in thread: ThreadSelection) -> ThreadReplyTarget {
        guard let event = item.shownEvent, let header = TimelineRowHeader.header(of: item.content) else {
            return .withheld
        }
        return ThreadReplyRule.target(of: event, rooting: header.rooting, in: thread)
    }

    /// What the row action reaches: an account action the server carries out, or the Mac's own work (copying, links,
    /// the source, loading a gap), which every account has.
    private var reach: RowActionReach {
        switch self {
        case .reply: .account(.reply)
        case .react: .account(.react)
        case .replyInThread: .account(.replyInThread)
        case .edit: .account(.edit)
        case .delete: .account(.redact)
        case .report: .account(.report)
        case .endPoll: .account(.poll)
        case .copy, .copyLink, .viewSource, .viewReactions, .loadMissing, .tryAgain, .sendNow, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices, .sendAnyway,
            .deleteUnsent, .showMessage, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
            .saveToFile, .cancelUpload, .dismissNotice, .open, .openInMaps, .pollDetails:
