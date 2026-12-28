package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricStrings
package import FabricSync
internal import FabricStore
internal import FabricProtocol
internal import Foundation

/// The words a timeline row shows besides a message's own text, from FabricStrings (ES 1.8.5, 1.8.13): sender names,
/// one-line descriptions of state changes, media, calls and placeholders, and the gap row's state.
///
/// Cells and accessibility labels both read these, so what VoiceOver says for a row is what the row shows. User text
/// is only ever an argument of a string, never a format (C98).
nonisolated package enum TimelineText {
    /// The pill target naming the account, drawn amber: on your own messages too, as Slack draws them.
    package static func ownMention(in message: MessageItem) -> MentionTarget? {
        if message.header.authorship == .own {
            return .user(message.header.sender)
        }
        guard case .naming(let user) = message.mentionsOfYou.pills else { return nil }
        return .user(user)
    }

    /// The sender as shown: the member's name, or the user ID while no name is known.
    package static func sender(_ label: SenderLabel) -> UserText {
        SenderText.text(of: label)
    }

    /// The sender's name as a list row draws it (the Mentions view's rows, DESIGN.md 3.5.6): `sender(_:)`'s words.
    package static func senderName(_ label: SenderLabel) -> String {
        SenderText.text(of: label).revealForDisplay()
    }

    /// The account's action before its room-member name is available.
    static var you: UserText { UserText(L10n.timelineYou()) }

    /// An action starts with its actor even in a continuation row, preserving the body’s rich formatting.
    static func emote(_ body: RichDocument, sender: UserText) -> RichDocument {
        guard case .paragraph(let words)? = body.blocks.first else {
            return RichDocument(blocks: [.paragraph([.text(sender)])] + body.blocks)
        }
        return RichDocument(blocks: [.paragraph([.text(sender), .text(" ")] + words)] + body.blocks.dropFirst())
    }

    /// An oversized edit should not take up the whole conversation. Copy still uses the full body.
    static func unsentEdit(_ echo: OutgoingEchoItem) -> String {
        guard let document = echo.document else { return L10n.timelineUnsentEditMissing() }
        let preview = PlainProjection.text(of: document, for: .preview(TimelineRowDescription.vocabulary), names: NoMentionNames())
        return preview == UserText("") ? L10n.timelineUnsentEditMissing() : L10n.timelineUnsentEdit(preview: preview)
    }

    /// The one-line text of a row that shows no rich document: state changes, media, calls, placeholders, gaps.
    package static func summary(of content: TimelineItemContent, context: TimelineRowContext) -> String {
        switch content {
        case .message(let message): VisibleText.shown(of: message.document)
        case .media(let media): mediaSummary(media)
        case .location: L10n.previewLocation()
        case .call(let call): callSummary(call)
        case .verificationRequest(_, let line): VerificationLineText.sentence(of: line)
        case .poll(let poll): L10n.previewPoll(question: poll.question)
        case .stateChange(let change): StateChangeText.text(of: change)
        case .collapsedRun(let run): RunSentence.text(of: run)
        case .redacted: L10n.timelineRedacted()
        case .awaitingDecryption: L10n.timelineAwaitingDecryption()
        case .undecryptable(_, let reason): UndecryptableText.line(of: reason)
        case .unsupported: L10n.timelineUnsupported()
        case .fromUnverifiedDevice(let header): L10n.timelineFromUnverifiedDevice(name: sender(header.senderLabel))
        case .gap(let gap): gapSummary(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        case .windowEdge(.older): L10n.timelineOlderMessages()
        case .windowEdge(.newer): L10n.timelineNewerMessages()
        case .boundary(.roomStart): L10n.timelineRoomStart()
        case .boundary(.visibilityLimit): L10n.timelineHistoryHidden()
        case .daySeparator(let separator): DayDividerLabel.text(of: separator, today: context.today, locale: context.locale)
        case .readMarker: L10n.timelineReadMarker()
        case .outgoing(let echo) where echo.kind == .edit: unsentEdit(echo)
        case .outgoing(let echo): echo.heldAct.map(HeldActWords.text(of:)) ?? echo.body?.revealForDisplay() ?? L10n.timelineSending()
        }
    }

    /// The sentence of a quiet system row (DESIGN C46), which reads nothing of the row context: a call, a verification
    /// request, a folded run, a removed message, the history limit; nil for any other row.
    package static func compactSummary(of content: TimelineItemContent) -> String? {
        switch content {
        case .call(let call): callSummary(call)
        case .verificationRequest(_, let line): VerificationLineText.sentence(of: line)
        case .collapsedRun(let run): RunSentence.text(of: run)
        case .redacted: L10n.timelineRedacted()
        case .boundary(.visibilityLimit): L10n.timelineHistoryHidden()
        default: nil
        }
    }

    /// One display decision for the gap's words, spinner and remedy.
    nonisolated enum GapState: Sendable, Equatable {
        /// History is filling automatically or a request is already running.
        case loading
        /// No connection to make the request.
        case offline
        /// The requested gap cannot be filled.
        case unavailable
        /// An attempt failed but a retry is possible.
        case failed

        /// How the row speaks its current state.
        var words: String {
            switch self {
            case .loading: L10n.timelineGapLoading()
            case .offline: L10n.timelineGapOffline()
            case .unavailable: L10n.timelineGapUnavailable()
            case .failed: L10n.timelineGapFailed()
            }
        }
    }

    /// The same history state feeds visible and spoken presentation.
    static func gapState(_ gap: GapItem, activity: PaginationActivity, freshness: StreamFreshness) -> GapState {
        switch (activity, freshness, gap.fill) {
        case (.loading(let loading), _, _) where loading == gap.gap: .loading
        case (.unavailable(let unavailable), _, _) where unavailable == gap.gap: .unavailable
        case (_, _, .unavailable): .unavailable
        case (_, .offline, _): .offline
        case (.failing(let failing, _), _, _) where failing == gap.gap: .failed
        case (_, _, .retrying): .failed
        case (_, _, .idle): .loading
        }
    }

    /// The gap row's accessible description.
    package static func gapSummary(_ gap: GapItem, activity: PaginationActivity, freshness: StreamFreshness) -> String {
        let state = gapState(gap, activity: activity, freshness: freshness)
        guard let date = gapAnchor(gap) else { return state.words }
        return state.words + " · After " + date
    }

    static func gapAnchor(_ gap: GapItem) -> String? {
        guard let after = gap.after else { return nil }
        let date = Date(timeIntervalSince1970: Double(after.milliseconds) / 1_000)
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// The line of a media row: its kind, and the file name for files.
    private static func mediaSummary(_ media: MediaItem) -> String {
        switch media.kind {
        case .image: L10n.previewImage()
        case .video: L10n.previewVideo()
        case .audio: L10n.previewAudio()
        case .sticker: L10n.previewSticker()
        case .file: L10n.previewFile(fileName: media.media.fileName(body: media.body.revealForDisplay()).value)
        }
    }

    /// The line of a call event.
    static func callSummary(_ call: CallItem, fittedName: String? = nil) -> String {
        let name = fittedName.map { UserText($0) } ?? sender(call.header.senderLabel)
        return switch call.event {
        case .invited(.voice): L10n.timelineCallStarted(sender: name)
        case .invited(.video): L10n.timelineVideoCallStarted(sender: name)
        case .ignored(.voice, .publicConversation), .ignored(.voice, .notificationSettings): L10n.timelineCallSilenced(sender: name)
        case .ignored(.video, .publicConversation), .ignored(.video, .notificationSettings): L10n.timelineVideoCallSilenced(sender: name)
        case .ignored(.voice, .forAnotherMember(let invitee)): L10n.timelineCallForOther(sender: name, invitee: UserText(invitee.rawValue))
        case .ignored(.video, .forAnotherMember(let invitee)): L10n.timelineVideoCallForOther(sender: name, invitee: UserText(invitee.rawValue))
        case .answered: L10n.timelineCallAnswered(sender: name)
        case .ended: L10n.timelineCallEnded(sender: name)
        case .rejected: L10n.timelineCallDeclined(sender: name)
        }
    }
}

/// A folded run of membership changes in words, as Slack writes its quiet rows (`messages/013` "sieun joined
/// #sglab-fwd-src.", `messages/034` "Also, JhonnyD and 2 others joined."): one sentence per kind of change, in the order
/// the kinds first happen, each naming one person, two, or the first and how many others. A person who joined in the run
/// is named only as joining: their invitation and the profile they set on joining are part of it.
nonisolated package enum RunSentence {
    /// The kinds of change a sentence names.
    package enum Kind: Hashable, CaseIterable, Sendable {
        /// Joins.
        case joined
        /// Invitations, third-party ones bound to a member included.
        case invited
        /// A member's own leave.
        case left
        /// Declined invitations.
        case declined
        /// Withdrawn invitations.
        case withdrawn
        /// Name or picture changes.
        case profile
        /// A membership Fabric does not name.
        case other
    }

    /// The run's sentences, separated by a space.
    package static func text(of run: CollapsedRun) -> String {
        groups(of: run).map { kind, people in sentence(kind, names: names(people), count: people.count) }.joined(separator: " ")
    }

    /// The kind of the run's first sentence, which picks its glyph.
    package static func leadingKind(of run: CollapsedRun) -> Kind? {
        groups(of: run).first?.kind
    }

    /// The people of each kind, in the order the kinds first happen and each person once per kind; a joiner's invitation
    /// and profile changes in the run are left out.
    static func groups(of run: CollapsedRun) -> [(kind: Kind, people: [UserText])] {
        var order: [Kind] = []
        var people: [Kind: [UserId]] = [:]
        var names: [UserId: UserText] = [:]
        for change in run.changes {
            let kind = kind(of: change.kind)
            names[change.subject] = names[change.subject] ?? change.subjectName ?? UserText(change.subject.rawValue)
            if people[kind] == nil {
                order.append(kind)
            }
            if !(people[kind] ?? []).contains(change.subject) {
                people[kind, default: []].append(change.subject)
            }
        }
        return order.map { kind in (kind, (people[kind] ?? []).compactMap { names[$0] }) }
    }

    /// The sentence kind of one change.
    private static func kind(of change: MembershipChangeKind) -> Kind {
        switch change {
        case .joined: .joined
        case .invited, .thirdPartyInviteBound: .invited
        case .left: .left
        case .declinedInvite: .declined
        case .inviteWithdrawn: .withdrawn
        case .profileChanged: .profile
        case .other, .kicked, .banned, .kickedAndBanned, .unbanned, .knocked, .knockedAgain, .knockAccepted, .knockWithdrawn, .knockDeclined: .other
        }
    }

    /// One person, two, or the first and how many others.
    private static func names(_ people: [UserText]) -> String {
        switch people.count {
        case 0: ""
        case 1: people[0].revealForDisplay()
        case 2: L10n.timelineRunNamesTwo(first: people[0], second: people[1])
        default: L10n.timelineRunNamesMany(first: people[0], others: people.count - 1)
        }
    }

    /// One kind's sentence about `names`, `count` people.
    private static func sentence(_ kind: Kind, names: String, count: Int) -> String {
        switch kind {
        case .joined: L10n.timelineRunJoined(names: names)
        case .invited: count == 1 ? L10n.timelineRunInvitedOne(names: names) : L10n.timelineRunInvitedMany(names: names)
        case .left: L10n.timelineRunLeft(names: names)
        case .declined: L10n.timelineRunDeclined(names: names)
        case .withdrawn: count == 1 ? L10n.timelineRunWithdrawnOne(names: names) : L10n.timelineRunWithdrawnMany(names: names)
        case .profile: L10n.timelineRunProfile(names: names)
        case .other: L10n.timelineRunOther(names: names)
        }
    }
}

/// A sender label as text.
nonisolated package enum SenderText {
    /// The member's name, or the user ID while no name is known.
    package static func text(of label: SenderLabel) -> UserText {
        switch label {
        case .named(let name): name
        case .userId(let user): UserText(user.rawValue)
        }
    }
}

/// A room change's sentence as Slack writes it under the name of the person who made it ("joined", "set the channel
/// topic: …", `messages/029`, `034`): the change without its actor, whom the row's name row already shows. VoiceOver and
/// the compact rows keep the whole sentence (`TimelineText.summary`).
nonisolated package enum StateChangePredicate {
    /// The sentence of `item` under its sender's name.
    package static func text(of item: StateChangeItem) -> String {
        switch item.change {
        case .membership(let change):
            if item.showsProfileDetails, case .profileChanged(let details) = change.kind {
                return profile(details)
            }
            return membership(change, sender: item.header.sender)
        case .roomName(.some(let name)): return L10n.eventRoomNamed(name: name)
        case .roomName(.none): return L10n.eventRoomNameRemoved()
        case .topic(.some(let topic)): return L10n.eventTopicSet(topic: topic)
        case .topic(.none): return L10n.eventTopicCleared()
        case .avatar: return L10n.eventAvatarChanged()
        case .encryptionEnabled: return L10n.eventEncryptionEnabled()
        case .created: return L10n.eventRoomCreated()
        case .joinRules, .historyVisibility, .powerLevels, .canonicalAlias: return L10n.eventSettingsChanged()
        case .pinnedEvents: return L10n.eventPinsChanged()
        case .tombstone: return L10n.eventRoomReplaced()
        case .policyRule(_, .removed): return L10n.eventPolicyRuleRemoved()
        case .policyRule(_, .rule(let tile)):
            let rule =
                switch tile.recommendation {
                case .ban: L10n.eventPolicyRuleBan(entity: tile.entity)
                case .takedown: L10n.eventPolicyRuleTakedown(entity: tile.entity)
                case .other(let recommendation): L10n.eventPolicyRuleOther(entity: tile.entity, recommendation: UserText(recommendation))
                }
            return tile.reason.map { L10n.statePolicyRuleWithReason(rule: rule, reason: $0) } ?? rule
        case .policyServer(.some(let server)): return L10n.eventPolicyServerSet(server: server)
        case .policyServer(.none): return L10n.eventPolicyServerRemoved()
        case .serverACL: return L10n.eventServerACLChanged()
        case .thirdPartyInvite(let invitee): return L10n.eventThirdPartyInvite(invitee: invitee)
        case .thirdPartyInviteRevoked(.some(let invitee)): return L10n.eventThirdPartyInviteRevoked(invitee: invitee)
        case .thirdPartyInviteRevoked(.none): return L10n.eventThirdPartyInviteRevokedUnnamed()
        }
    }

    /// The sentence of one member's change under the name of `sender`, who made it: the member's own change says only
    /// what they did; a change someone made about another member names that member.
    private static func membership(_ change: MembershipChange, sender: UserId) -> String {
        let member = change.subjectName ?? UserText(change.subject.rawValue)
        return switch change.kind {
        case .joined: L10n.eventMemberJoined()
        case .left: L10n.eventMemberLeft()
        case .invited: L10n.eventMemberInvited(member: member)
        case .declinedInvite: L10n.eventMemberDeclined()
        case .inviteWithdrawn: L10n.eventMemberInviteWithdrawn(member: member)
        case .kicked: L10n.eventMemberRemoved(member: member)
        case .banned: L10n.eventMemberBanned(member: member)
        case .unbanned: L10n.eventMemberUnbanned(member: member)
        case .kickedAndBanned: L10n.eventMemberRemovedAndBanned(member: member)
        case .knocked: L10n.eventMemberKnocked()
        case .knockedAgain: L10n.eventMemberKnockedAgain()
        case .knockAccepted: L10n.eventMemberKnockAccepted(member: member)
        case .knockWithdrawn: L10n.eventMemberKnockWithdrawn()
        case .knockDeclined: L10n.eventMemberKnockDeclined(member: member)
        case .thirdPartyInviteBound(let invitation): L10n.memberThirdPartyInviteBound(invitation: invitation, member: member)
        case .profileChanged: L10n.eventMemberProfileChanged()
        case .other: change.subject == sender ? L10n.eventMemberChangedOwn() : L10n.eventMemberChanged(member: member)
        }
    }

    /// The recorded changes, so two profile events by the same person can be told apart.
    static func profile(_ change: ProfileChange) -> String {
        let name = switch change.name {
        case .unchanged: nil as String?
        case .set(let name, .some(let previous)): L10n.eventMemberNameChanged(previous: previous, name: name)
        case .set(let name, .none): L10n.eventMemberNameSet(name: name)
        case .removed(let previous): L10n.eventMemberNameRemoved(previous: previous)
        }
        let avatar = switch change.avatar {
        case .unchanged: nil as String?
        case .changed: L10n.eventMemberAvatarChanged()
        case .removed: L10n.eventMemberAvatarRemoved()
        }
        if let name, let avatar {
            return L10n.eventMemberNameAndAvatarChanged(nameChange: name, avatarChange: avatar)
        }
        return name ?? avatar ?? L10n.eventMemberProfileChanged()
    }
}

/// The one-line descriptions of state changes.
nonisolated private enum StateChangeText {
    /// The line of `item`: who changed what.
    static func text(of item: StateChangeItem) -> String {
        let sender = SenderText.text(of: item.header.senderLabel)
        switch item.change {
        case .membership(let change):
            if item.showsProfileDetails, case .profileChanged(let details) = change.kind {
                let member = change.subjectName ?? UserText(change.subject.rawValue)
                return L10n.eventMemberProfileSummary(member: member, change: StateChangePredicate.profile(details))
            }
            return membership(change)
        case .roomName(.some(let name)): return L10n.stateRoomNamed(sender: sender, name: name)
        case .roomName(.none): return L10n.stateRoomNameRemoved(sender: sender)
        case .topic(.some(let topic)): return L10n.stateTopicChanged(sender: sender, topic: topic)
        case .topic(.none): return L10n.stateTopicRemoved(sender: sender)
        case .avatar: return L10n.stateAvatarChanged(sender: sender)
        case .encryptionEnabled: return L10n.stateEncryptionEnabled(sender: sender)
        case .created: return L10n.stateRoomCreated(sender: sender)
        case .joinRules, .historyVisibility, .powerLevels, .canonicalAlias: return L10n.stateSettingsChanged(sender: sender)
        case .pinnedEvents: return L10n.statePinsChanged(sender: sender)
        case .tombstone: return L10n.stateRoomReplaced(sender: sender)
        case .policyRule(_, .removed): return L10n.statePolicyRuleRemoved(sender: sender)
        case .policyRule(_, .rule(let tile)): return policyRule(tile, sender: sender)
        case .policyServer(.some(let server)): return L10n.statePolicyServerSet(sender: sender, server: server)
        case .policyServer(.none): return L10n.statePolicyServerRemoved(sender: sender)
        case .serverACL: return L10n.stateServerACLChanged(sender: sender)
        case .thirdPartyInvite(let invitee): return L10n.stateThirdPartyInvite(sender: sender, invitee: invitee)
        case .thirdPartyInviteRevoked(.some(let invitee)): return L10n.stateThirdPartyInviteRevoked(sender: sender, invitee: invitee)
        case .thirdPartyInviteRevoked(.none): return L10n.stateThirdPartyInviteRevokedUnnamed(sender: sender)
        }
    }

    /// The line of a policy rule in force: what it recommends about which entity, then the list owner's reason.
    static func policyRule(_ tile: ModerationPolicyTile, sender: UserText) -> String {
        let rule =
            switch tile.recommendation {
            case .ban: L10n.statePolicyRuleBan(sender: sender, entity: tile.entity)
            case .takedown: L10n.statePolicyRuleTakedown(sender: sender, entity: tile.entity)
            case .other(let recommendation): L10n.statePolicyRuleOther(sender: sender, entity: tile.entity, recommendation: UserText(recommendation))
            }
        return tile.reason.map { L10n.statePolicyRuleWithReason(rule: rule, reason: $0) } ?? rule
    }

    /// The line of one member's change.
    static func membership(_ change: MembershipChange) -> String {
        let subject = change.subjectName ?? UserText(change.subject.rawValue)
        return switch change.kind {
        case .joined: L10n.memberJoinedRoom(member: subject)
        case .left: L10n.memberLeftRoom(member: subject)
        case .invited: L10n.memberInvited(member: subject)
        case .declinedInvite: L10n.memberDeclined(member: subject)
        case .inviteWithdrawn: L10n.memberInviteWithdrawn(member: subject)
        case .kicked: L10n.memberRemoved(member: subject)
        case .banned: L10n.memberBanned(member: subject)
        case .unbanned: L10n.memberUnbanned(member: subject)
        case .kickedAndBanned: L10n.memberRemovedAndBanned(member: subject)
        case .knocked: L10n.memberKnocked(member: subject)
        case .knockedAgain: L10n.memberKnockedAgain(member: subject)
        case .knockAccepted: L10n.memberKnockAccepted(member: subject)
        case .knockWithdrawn: L10n.memberKnockWithdrawn(member: subject)
        case .knockDeclined: L10n.memberKnockDeclined(member: subject)
        case .thirdPartyInviteBound(let invitation): L10n.memberThirdPartyInviteBound(invitation: invitation, member: subject)
        case .profileChanged: L10n.memberProfileChanged(member: subject)
        case .other: L10n.memberChanged(member: subject)
        }
    }
}
