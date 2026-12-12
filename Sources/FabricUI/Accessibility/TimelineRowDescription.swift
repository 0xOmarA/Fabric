package import FabricCore
package import FabricMedia
package import FabricPresentation
package import FabricRichText
internal import FabricE2EE
internal import FabricStore
internal import FabricStrings
internal import FabricTextLayout
internal import FabricWork
package import FabricSync
package import Foundation

/// What VoiceOver reads for one timeline row and which actions it offers (ES 1.8.9, C102).
///
/// One element per row: the label is "sender, time, reply context, text, shield, edited, reactions, thread", where a rich reply's
/// context is the words its row shows ("replied to Ava Chen" and the quote's line, DESIGN.md C52), and the text is the
/// accessibility projection of the message (structure words, spoilers announced as hidden) or the row's one-line
/// summary; the actions are the ones the context menu and the hover bar offer for the same row, so no action is
/// hover-only. The shield is one short word or phrase in the label ("unverified device"), so a run of messages from one
/// sender does not repeat a sentence on every row; its full sentence is the row's help, which VoiceOver reads after a
/// pause or on request (DESIGN 3.32.3). Labels are built only when an assistive application asks, so a timeline nobody
/// listens to never projects text.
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
    /// The shield's full sentence or the refused sender's explanation, when present (DESIGN 3.32.3).
    package let help: String?

    /// The description of `item` in `context`, its spoilers read as `spoilers` says (revealed only once the person
    /// revealed every spoiler of the message).
    package init(item: TimelineItem, context: TimelineRowContext, spoilers: SpoilerSpeech = .hidden) {
        label = Self.label(of: item, context: context, spoilers: spoilers)
        actions = TimelineRowAction.available(for: item, in: context)
        help = Self.help(of: item)
    }

    /// The full sentence for a row's shield or a refused sender.
    package static func help(of item: TimelineItem) -> String? {
        if case .outgoing = item.content {
            return nil
        }
        if case .undecryptable(_, let reason) = item.content,
            reason == .invalid(.senderMismatch) || reason == .invalid(.senderIdentityChanged)
        {
            return UndecryptableText.sentence(of: reason)
        }
        return TimelineRowHeader.header(of: item.content).flatMap(shieldSentence(of:))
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
        let heading = [SenderText.text(of: header.senderLabel).revealForDisplay(), TimelineRowLines.shownTime(header.time, day: header.day, instant: header.timestamp, context: context)]
        return (heading + eventDetails(of: item, header: header, context: context, spoilers: spoilers))
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The words after the sender and time. A search result supplies its own heading, including the date.
    static func eventDetails(of item: TimelineItem, header: EventHeader, context: TimelineRowContext, spoilers: SpoilerSpeech) -> [String] {
        var parts: [String] = []
        if case .to(let quote) = item.content.reply {
            // The words the context and the quote show, the quote's line read even where the original is the row above
            // and the line is not drawn, so a VoiceOver user hears what is answered.
            let words = ReplyQuoteText.of(quote, context: context)
            parts.append(words.context)
            parts.append(words.line)
        }
        parts.append(text(of: item.content, context: context, spoilers: spoilers))
        // A mention of you that no pill in the body shows is said, since the row draws nothing for it.
        if header.authorship == .others, mentionsOfYou(in: item.content).badge == .shown {
            parts.append(L10n.a11yMentionsYou())
        }
        // The line under the newest message from before this Mac, as drawn; its fix is the row's Encryption Settings….
        if let history = context.historyKeys, history.row == item.id {
            parts.append(history.words)
        }
        // The label reads the shield's short wording after the body. A legacy collapsed row already names its warning.
        if case .fromUnverifiedDevice = item.content {
        } else if let word = shieldWord(of: header) {
            parts.append(word)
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
        // The replies bar's own words while the thread has replies the person has not read ("3 new replies", R18), so
        // VoiceOver hears what the bar shows; the number of replies in the thread otherwise, and always in the thread's own
        // card, where the bar is a divider that says no "new".
        if case .root(let replies, _) = header.thread {
            let unread = context.thread == .thread(root: header.event) ? 0 : header.replies?.unread.count ?? 0
            let count = Int(clamping: replies.shownCount)
            parts.append(
                unread > 0 ? L10n.actionsNewReplies(count: unread) : count == 1 ? L10n.a11yThreadRepliesOne() : L10n.a11yThreadReplies(count: count))
        }
        if let held = heldLabel(of: item) {
            parts.append(held)
        }
        return parts
    }

    /// The mention facts of a message or media row.
    private static func mentionsOfYou(in content: TimelineItemContent) -> MentionsOfYou {
        switch content {
        case .message(let message): message.mentionsOfYou
        case .media(let media): media.mentionsOfYou
        default: .unmentioned
        }
    }

    /// An echo's label: the account's name, the time the timeline first showed it, its text, and its state at the end
    /// (DESIGN 3.12.5): "sending" after 2 s, the waiting reason, the suspension's sentence, or "not delivered" or "not
    /// sent" with the reason sentence, so a failure is never shown by colour and a glyph alone.
    private static func echoLabel(of item: TimelineItem, echo: OutgoingEchoItem, context: TimelineRowContext) -> String {
        let sender = item.placement.ownSender.map { SenderText.text(of: $0.label).revealForDisplay() } ?? L10n.timelineYou()
        var parts = [
            sender, echo.stamp.map { TimelineRowLines.shownTime($0.time, day: $0.day, instant: $0.instant, context: context) } ?? "", TimelineText.summary(of: item.content, context: context),
        ]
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
            if case .behindNotSent = echo.queue {
                return words
            }
            if case .slowedByServer = echo.queue {
                switch echo.phase {
                case .queued, .sending, .uploading, .waiting: return L10n.a11ySendingSlowed()
                case .sent, .blocked, .failed, .withdrawn: return nil
                }
            }
            switch echo.phase {
            case .queued, .sending, .waiting(.targetSent): return L10n.a11ySending()
            case .uploading, .waiting: return words
            case .sent, .blocked, .failed, .withdrawn: return nil
            }
        }
    }

    /// The short word or phrase of the shield the name row draws for `header`'s authenticity (`TimelineRowLines.shield`),
    /// or nil where it draws none (DESIGN 3.32.3).
    package static func shieldWord(of header: EventHeader) -> String? {
        shieldWord(of: header.authenticity)
    }

    /// The same shield wording for a search hit whose event header is still being read.
    static func shieldWord(of authenticity: AuthenticityMark) -> String? {
        switch authenticity {
        case .sentInClear(.message): return L10n.a11yShieldNotEncrypted()
        case .sentInClear(.ignoredEdit): return L10n.a11yShieldEditNotEncrypted()
        case .notEncrypted, .decrypted(.verified), .decrypted(.sharedByInviter): return nil
        case .decrypted(.crossSignedUnverifiedUser): return L10n.a11yShieldUnverifiedIdentity()
        case .decrypted(.identitylessDevice): return L10n.a11yShieldNoVerification()
        case .decrypted(.notCrossSigned): return L10n.a11yShieldUnverifiedDevice()
        case .decrypted(.unauthenticatedSource): return L10n.a11yShieldUnconfirmedKey()
        case .decrypted(.deletedDevice): return L10n.a11yShieldSignedOutDevice()
        case .decrypted(.otherUsersDevice): return L10n.a11yShieldOtherPersonsDevice()
        case .decrypted(.senderIdentityChanged): return L10n.a11yShieldIdentityChanged()
        }
    }

    /// The full sentence of the shield the name row draws for `header`'s authenticity, the row's help, or nil where it
    /// draws none (DESIGN 3.32.3).
    package static func shieldSentence(of header: EventHeader) -> String? {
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
        case .decrypted(.otherUsersDevice(let owner)):
            return L10n.a11yAuthenticityOtherUsersDevice(owner: UserText(owner.rawValue), name: name)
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
    /// A leading gap being filled during a room switch. Only its transient loading ink waits.
    package var deferredLoadingGap: HistoryGap?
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
    /// Whether the account's server publishes a usable support contact.
    package let serverSupportAvailable: Bool
    /// Whether the time beside a sender carries its day, as on a pinned message's card (`CardTimeLabel`).
    package let datesTimes: Bool
    /// The clock's current minute, which a thread's times count back from ("22 minutes ago"); nil where they don't.
    package let minute: ServerInstant?

    /// A context from its parts; a full account's unless `capabilities` says otherwise, with the room's power rules
    /// not read unless `room` gives them, Forward…'s destinations not read unless `forwarding` gives them, in the main timeline unless `thread` says otherwise, with the day not known
    /// unless `today` gives it.
    package init(
        backward: PaginationActivity, gaps: [HistoryGap: PaginationActivity] = [:], freshness: StreamFreshness, names: any MentionNameLookup,
        locale: Locale, capabilities: AccountCapabilities = .member, room: RowRoomCapabilities = .notRead, forwarding: ForwardReach = .unknown,
        thread: ThreadSelection = .main,
        today: TranscriptToday = .unknown, intro: TranscriptIntroState = .unknown, liveCall: TimelineRowID? = nil,
        introPresence: PresenceMark? = nil, remedies: UndecryptableRemedies = .unknown, historyKeys: HistoryKeysLine? = nil,
        linkedRoom: RoomId? = nil, serverSupportAvailable: Bool = false, datesTimes: Bool = false, minute: ServerInstant? = nil
    ) {
        self.minute = minute
        self.serverSupportAvailable = serverSupportAvailable
        self.datesTimes = datesTimes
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
            && linkedRoom == other.linkedRoom && serverSupportAvailable == other.serverSupportAvailable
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
            lhs.linkedRoom == rhs.linkedRoom, lhs.serverSupportAvailable == rhs.serverSupportAvailable, lhs.datesTimes == rhs.datesTimes,
            lhs.minute == rhs.minute,
            same(lhs.backward, rhs.backward),
            lhs.gaps.count == rhs.gaps.count, lhs.deferredLoadingGap == rhs.deferredLoadingGap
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
    /// Mark the conversation unread from this message (Slack's Mark unread): the New line moves above it and the
    /// conversation counts it and every later message until it is read again; nothing another person sees changes.
    case markUnreadFromHere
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
    /// Asks for consent before sending a message that was held and then kept unencrypted.
    case sendUnencrypted
    /// Send a text message the server found too long as a text file (DESIGN 3.12.2).
    case sendAsFile
    /// Choose a smaller replacement for a failed file upload.
    case chooseSmallerFile
    /// Open the page an account-limit refusal points to (DESIGN 3.12.2).
    case learnMore
    /// Write to the administrator a resource-limit refusal names (DESIGN 3.12.2).
    case contactAdministrator
    /// Opens the server's published support contacts when a resource-limit refusal supplies no usable link.
    case contactServerSupport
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
        L10nResolver.main.render(titleKey, arguments: [])
    }

    /// The localized action identity shared by menus and shortcut settings.
    var titleKey: L10nKey {
        switch self {
        case .reply: .actionReply
        case .react: .actionReact
        case .viewReactions: .actionViewReactions
        case .replyInThread: .actionReplyInThread
        case .edit: .actionEdit
        case .copy: .actionCopy
        case .copyLink: .actionCopyLink
        case .forward: .actionsMenuForward
        case .pin: .actionsMenuPin
        case .unpin: .actionsMenuUnpin
        case .delete: .actionDelete
        case .viewSource: .actionViewSource
        case .report: .messageMenuReport
        case .loadMissing: .timelineFixTryAgain
        case .tryAgain: .timelineFixTryAgain
        case .sendNow: .timelineFixSendNow
        case .sendUnencrypted: .timelineFixSendUnencrypted
        case .sendAsFile: .timelineFixSendAsFile
        case .chooseSmallerFile: .timelineFixChooseSmallerFile
        case .learnMore: .timelineFixLearnMore
        case .contactAdministrator: .timelineFixContactAdministrator
        case .reviewDevices: .timelineFixReviewDevices
        case .sendAnyway: .timelineFixSendAnyway
        case .deleteUnsent: .timelineFixDeleteMessage
        case .showMessage: .timelineShowMessage
        case .openEncryptionSettings: .timelineEncryptionSettings
        case .explainUnreadable: .timelineUndecryptableWhy
        case .restoreFromRecoveryKey: .timelineRestoreFromRecoveryKey
        case .importKeys: .timelineImportKeys
        case .setUpRecovery: .timelineSetUpRecovery
        case .verifyThisMac: .timelineVerifyThisMac
        case .saveToFile: .actionSaveToFile
        case .open: .actionOpen
        case .cancelUpload: .actionCancelUpload
        case .dismissNotice: .timelineFixDismiss
        case .openInMaps: .actionOpenInMaps
        case .endPoll: .actionEndPoll
        case .pollDetails: .actionPollDetails
        case .contactServerSupport: .menuContactServerSupport
        case .markUnreadFromHere: .actionMarkUnreadFromHere
        }
    }

    /// `available(for:capabilities:room:forwarding:thread:)` with the parts of `context`.
    package static func available(for item: TimelineItem, in context: TimelineRowContext) -> [TimelineRowAction] {
        if case .gap(let gap) = item.content {
            // The gap's button, as the row shows it: Try Again after its own request failed in this process too.
            return TimelineRowLines.gapOffersLoading(gap, context: context) ? [.loadMissing] : []
        }
        let actions = available(
            for: item, capabilities: context.capabilities, room: context.room, forwarding: context.forwarding, thread: context.thread,
            linkedRoom: context.linkedRoom, serverSupportAvailable: context.serverSupportAvailable)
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
        thread: ThreadSelection = .main, linkedRoom: RoomId? = nil, serverSupportAvailable: Bool = false
    ) -> [TimelineRowAction] {
        // A deleted message that roots the thread shown is Slack's deleted root there too.
        let deletedRoot: Bool = if case .redacted = item.content, let event = item.shownEvent { thread == .thread(root: event) } else { false }
        let every = deletedRoot ? [.markUnreadFromHere] : everyAction(for: item, serverSupportAvailable: serverSupportAvailable)
        return every.filter { action in
            guard action != .copyLink || hasLink(item, in: linkedRoom) else {
                return false
            }
            guard action != .replyInThread || (thread == .main && threadReply(on: item, in: thread) != .withheld) else {
                return false
            }
            let own = TimelineRowHeader.header(of: item.content)?.authorship == .own
            // A thread's root stands in the conversation too, so Mark unread from it marks the conversation.
            let isRoot = item.shownEvent.map { thread == .thread(root: $0) } ?? false
            return permits(action, own: own, capabilities: capabilities, room: room, forwarding: forwarding, thread: isRoot ? .main : thread)
        }
    }

    /// Whether the account of `capabilities` may take `action` on a message (its own when `own`) in a room of `room` and
    /// the timeline `thread`, whatever the message holds: Forward… while some conversation may qualify, Mark Unread from
    /// Here in the main timeline, and what the account and the room's rules allow.
    package static func permits(
        _ action: TimelineRowAction, own: Bool, capabilities: AccountCapabilities, room: RowRoomCapabilities, forwarding: ForwardReach,
        thread: ThreadSelection
    ) -> Bool {
        guard action != .forward || forwarding != .unreachable else {
            return false
        }
        // The conversation's unread state lives in its main timeline: a thread's rows have no such line.
        guard action != .markUnreadFromHere || thread == .main else {
            return false
        }
        let account =
            switch action.reach {
            case .account(let taken): capabilities.availability(of: taken, in: room.encryption) != .needsFullAccount
            case .local: true
            }
        let roomAllows =
            switch action {
            case .delete: room.allowsDeletion(ofOwn: own)
            case .endPoll: room.allowsEndingPoll(ofOwn: own)
            default: room.allows(action)
            }
        return account && roomAllows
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
        case .copy, .copyLink, .viewSource, .viewReactions, .loadMissing, .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway,
            .deleteUnsent, .showMessage, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
            .saveToFile, .cancelUpload, .dismissNotice, .open, .openInMaps, .pollDetails, .markUnreadFromHere:
            .local
        // Forward… sends nothing to this room, and its sends go through each destination's own gates; Pin and Unpin
        // send a state event, which guests may send on every server Fabric offers them (DESIGN.md 3.8.5).
        case .forward, .pin, .unpin:
            .local
        }
    }

    /// Whether the row's event has a link: its event ID, and the room's when known, are ones a link may carry.
    private static func hasLink(_ item: TimelineItem, in room: RoomId?) -> Bool {
        guard case .item(.event(let event)) = item.id else {
            return true
        }
        return LinkableIdentifier.accepts(event) && (room.map(LinkableIdentifier.accepts) ?? true)
    }

    /// The actions a row offers a full account: reply, react and threads on content one can answer; edit on own text
    /// messages; copy on text; forward on text and files; pin or unpin on messages, media, locations and polls (never on
    /// state events or removed messages); links, deletion of own events and the source on every stored event; loading on
    /// gaps.
    private static func everyAction(for item: TimelineItem, serverSupportAvailable: Bool) -> [TimelineRowAction] {
        switch item.content {
        case .message(let message):
            let own: [TimelineRowAction] = message.header.authorship == .own ? [.edit] : []
            // Delete on anyone's message, which the room's rules then decide: an own one by the account's right to redact,
            // another person's only where the account's power reaches the room's `redact` level (a moderator's removal).
            let deletion: [TimelineRowAction] = [.delete]
            let report: [TimelineRowAction] = message.header.authorship == .own ? [] : [.report]
            return [.reply, .react] + viewing(message.header) + [.replyInThread] + own + [.markUnreadFromHere, .copy, .copyLink, .forward, pinning(message.header)]
                + deletion + [.viewSource] + report
        case .media, .location, .poll:
            let header = TimelineRowHeader.header(of: item.content)
            let own = header?.authorship == .own
            let pin = header.map { [pinning($0)] } ?? []
            let save: [TimelineRowAction] = if case .media(let media) = item.content, media.kind != .sticker { [.saveToFile] } else { [] }
            // Slack forwards a file as it forwards a message.
            let forward: [TimelineRowAction] = if case .media = item.content { [.forward] } else { [] }
            let open: [TimelineRowAction] =
                switch item.content {
                case .media: [.open]
                // Open in Maps only on a position this app reads (`LocationCard`).
                case .location(let location) where LocationCard(location) != nil: [.openInMaps]
                default: []
                }
            // End Poll… on an open poll whose results were read; who may end it is the room's question.
            let end: [TimelineRowAction] = if case .poll(let poll) = item.content, poll.tally != nil, !poll.hasEnded { [.endPoll] } else { [] }
            // Poll Details while the card shows results: an undisclosed poll keeps its voters until it ends.
            let details: [TimelineRowAction] = if case .poll(let poll) = item.content, poll.tally != nil, poll.showsResults { [.pollDetails] } else { [] }
            let view = header.map(viewing) ?? []
            return open + [.reply, .react] + view + [.replyInThread, .markUnreadFromHere, .copyLink] + forward + save + pin + details + end + [.delete] + [.viewSource]
                + (own ? [] : [.report])
        case .call:
            return [.copyLink, .viewSource]
        case .undecryptable(_, let reason):
            // Why? where the popover says more than the row; Encryption Settings… where some account could have the fix.
            let why = UndecryptableText.link(of: reason).map { [$0] } ?? []
            let fix: [TimelineRowAction] =
                UndecryptableText.fix(of: reason, remedies: UndecryptableRemedies(thisMac: .unverified, keyStorage: true)) == nil ? [] : [.openEncryptionSettings]
            return why + fix + [.copyLink, .viewSource]
        case .redacted:
            // Slack's deleted root offers Mark unread (the window adds its thread's notifications); one Settings shows
            // keeps its link and source.
            return HoverBarCells.isDeletedRoot(item) ? [.markUnreadFromHere] : [.copyLink, .viewSource]
        case .stateChange, .verificationRequest, .awaitingDecryption, .unsupported:
            return [.copyLink, .viewSource]
        case .fromUnverifiedDevice:
            // Nothing that would read, answer, copy or show the hidden content: its source is its content.
            return [.showMessage, .copyLink]
        case .gap(let gap):
            // Try Again, only for a gap whose history failed to load; any other gap the app fills by itself.
            return gap.fill == .retrying ? [.loadMissing] : []
        case .outgoing(let echo):
            // The echo's own fixes; a held reaction, edit or deletion of it offers its fixes on its line, not here.
            if let fixes = SendingFixes(
                echo, server: item.placement.ownSender?.user.server.rawValue ?? "", serverSupportAvailable: serverSupportAvailable)
            {
                return fixes.actions
            }
            let upload = uploadCancellable(echo)
            return (echo.body == nil ? [] : [.copy]) + (upload ? [.cancelUpload] : []) + (!upload && waitingDeletable(echo) ? [.deleteUnsent] : [])
        case .collapsedRun, .boundary, .daySeparator, .readMarker, .windowEdge:
            // A window edge's one action is its button, which assistive tools reach by its title.
            return []
        }
    }

    /// Whether `echo` is a message still waiting to be sent that Delete takes back with nothing reaching the server
    /// (DESIGN 3.12.3): queued, waiting or sending while no request of it can have left this Mac (`OutgoingWithdrawal`). A
    /// send that may have left is never removed silently, so it offers no Delete.
    private static func waitingDeletable(_ echo: OutgoingEchoItem) -> Bool {
        guard echo.withdrawal == .possible else {
            return false
        }
        switch echo.phase {
        case .queued, .waiting, .sending: return true
        case .uploading, .sent, .blocked, .failed, .withdrawn: return false
        }
    }

    /// Whether `echo` is media whose upload can still be stopped: queued, waiting or uploading, before its message is
    /// sent (once it is sending, its bytes may have reached the server, and only a deletion takes it back).
    private static func uploadCancellable(_ echo: OutgoingEchoItem) -> Bool {
        guard echo.media != nil else {
            return false
        }
        switch echo.phase {
        case .queued, .waiting, .uploading: return true
        case .sending, .sent, .blocked, .failed, .withdrawn: return false
        }
    }

    /// View reactions on an event with reactions, nothing on one without.
    private static func viewing(_ header: EventHeader) -> [TimelineRowAction] {
        header.reactions.isEmpty ? [] : [.viewReactions]
    }

    /// Unpin from Conversation on an event the room's pinned list names, Pin to Conversation otherwise.
    private static func pinning(_ header: EventHeader) -> TimelineRowAction {
        header.pinned.isPinned ? .unpin : .pin
    }
}

/// The count a thread summary names.
extension ThreadReplyCount {
    /// The number of replies a summary names: the exact count, or the lower bound of an approximate one.
    fileprivate var shownCount: Int64 {
        switch self {
        case .exact(let count), .approximate(atLeast: let count): count
        }
    }
}

/// What a timeline row action reaches.
nonisolated private enum RowActionReach {
    /// This account action, which the account's capabilities may withhold.
    case account(AccountAction)
    /// Work on this Mac only.
    case local
}

/// The room's power rules as a timeline row reads them (DC 9.7).
nonisolated package enum RowRoomCapabilities: Sendable, Equatable {
    /// No room's rules were read (a context with no timeline model): no action they decide is offered.
    case notRead
    /// The shown room's rules.
    case read(RoomCapabilities)

    /// Whether the room's rules were read: false before the first read lands (`RoomCapabilitiesModel`), and for a
    /// context with no timeline model.
    package var rulesRead: Bool {
        switch self {
        case .notRead: false
        case .read(let capabilities): capabilities != RoomCapabilities.notRead(user: capabilities.user)
        }
    }

    /// Whether the room lets the timeline ask for link previews: not once its state says it turned them off
    /// (`RoomLinkPreviews`); allowed while nothing was read, where the room's encryption is unknown and nothing is asked.
    package var previewSetting: RoomPreviewSetting {
        switch self {
        case .read(let capabilities) where capabilities.linkPreviews == .turnedOff: .turnedOff
        case .read, .notRead: .allowed
        }
    }

    /// The room's encryption, which decides a guest's sends (ES 1.4.7); unknown while no rules were read.
    var encryption: CapabilityEncryption {
        switch self {
        case .notRead: .unknown
        case .read(let capabilities): capabilities.encryption
        }
    }

    /// Whether the room's rules allow `action`: Delete (an own event's redaction) only when the account may redact
    /// its own events, a known answer, so it stays out while the rules are not read or the answer is unknown (DC 9.7's
    /// one exception to "an unknown answer hides nothing", R078); Pin and Unpin, which apply at once, likewise only when
    /// the account may send `m.room.pinned_events` (DESIGN.md 3.8.5). Reply, Reply in Thread and Edit, which send a
    /// message, and Add Reaction, which sends a reaction, are left out where the rules refuse that send (read for the
    /// type on the wire, `RoomCapabilities.send`), so neither the message menu nor the hover bar leads into a send the
    /// room refuses, as the menu bar's message items do not (3.8.5, 3.29.4); an unknown answer hides nothing. Every
    /// other action today is decided elsewhere.
    package func allows(_ action: TimelineRowAction) -> Bool {
        switch (action, self) {
        case (.delete, .notRead), (.pin, .notRead), (.unpin, .notRead): false
        case (.delete, .read(let capabilities)): capabilities.redact(.own) == .allowed
        case (.pin, .read(let capabilities)), (.unpin, .read(let capabilities)): PinnedEventsReading.mayEditPins(with: capabilities) == .allowed
        case (.reply, .read(let capabilities)), (.replyInThread, .read(let capabilities)), (.edit, .read(let capabilities)):
            !Self.refuses(capabilities, "m.room.message")
        case (.react, .read(let capabilities)): !Self.refuses(capabilities, "m.reaction")
        case (.reply, .notRead), (.react, .notRead), (.replyInThread, .notRead), (.edit, .notRead), (.copy, _), (.copyLink, _), (.forward, _),
            (.viewSource, _), (.viewReactions, _), (.report, _), (.loadMissing, _), (.tryAgain, _), (.sendNow, _), (.sendUnencrypted, _), (.sendAsFile, _), (.chooseSmallerFile, _), (.learnMore, _), (.contactAdministrator, _), (.contactServerSupport, _), (.reviewDevices, _),
            (.sendAnyway, _), (.deleteUnsent, _), (.showMessage, _), (.openEncryptionSettings, _), (.explainUnreadable, _), (.restoreFromRecoveryKey, _), (.importKeys, _), (.setUpRecovery, _), (.verifyThisMac, _),
            (.saveToFile, _), (.cancelUpload, _), (.dismissNotice, _), (.open, _), (.openInMaps, _), (.pollDetails, _), (.markUnreadFromHere, _):
            true
        case (.endPoll, .notRead): false
        case (.endPoll, .read(let capabilities)): capabilities.redact(.others) == .allowed
        }
    }

    /// Whether the room's rules let the account end a poll, its own (`own`) or another person's (MSC3381: an end counts
    /// from the poll's sender or from a member who may redact other people's events), and send the end's type on the
    /// wire: a known answer only, as for Delete, so End Poll… never leads into an end the room refuses or that others
    /// would ignore.
    package func allowsEndingPoll(ofOwn own: Bool) -> Bool {
        guard case .read(let capabilities) = self, let type = try? EventType(SendRoomEventCommand.pollEndType),
            capabilities.send(type) == .allowed
        else {
            return false
        }
        return own || capabilities.redact(.others) == .allowed
    }

    /// Whether the room's rules allow Delete on an event, the account's own (`own`) or another person's: a known answer
    /// only, as for `allows(.delete)`; another person's needs the room's `redact` level (`redaction.yaml`).
    package func allowsDeletion(ofOwn own: Bool) -> Bool {
        guard case .read(let capabilities) = self else {
            return false
        }
        return capabilities.redact(own ? .own : .others) == .allowed
    }

    /// Whether `capabilities` refuse sending an event of the plaintext type `type`: a denial, never an unknown answer.
    private static func refuses(_ capabilities: RoomCapabilities, _ type: String) -> Bool {
        guard let type = try? EventType(type), case .denied = capabilities.send(type) else {
            return false
        }
        return true
    }
}
