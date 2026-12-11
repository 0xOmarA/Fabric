package import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricJSON
internal import FabricStore
internal import FabricSync
internal import FabricVoIP
package import FabricWork
internal import os

/// Handles a notification response in whichever role macOS delivers it to (PN 1.8.7, PN-D12, F-PN16, F-PN17).
///
/// Both roles install the same router before `finishLaunching`, and its effect does not depend on where it runs:
/// commands go to the account's inbox through `CommandSubmitter` before the OS completion handler runs, each with
/// `CommandOrigin.notificationResponse(identifier)`, so a reply that parks or fails raises the ledger's
/// `responseNotSent` alert instead of being silently stuck (attack R1-B10); activation navigates in-process in the
/// UI role and goes through `ActivationRelay` in the headless role. The inbox never refuses a writer of any build,
/// so a response received by an outdated headless process is committed like any other (backbone 3.8).
///
/// | Response | Effect |
/// |---|---|
/// | click, Verify | open the destination |
/// | Reply | DC's send in the room, in the notification's thread (N19); one that cannot be recorded goes back into the conversation's message box |
/// | Mark as Read | DC's mark-read at the notified event, or the whole room for a summary, with `userAction` evidence |
/// | Accept invite | record the join, then open the invitation's conversation |
/// | Decline invite | record the leave |
/// | Answer call, Call Back | open the call destination |
/// | Decline call | ES's reject through DC's room send on the call's lane, without opening a window (V5) |
/// | Ignore verification | EI's cancel of the flow |
/// | click on a `fab1.a.` notice | open its agent-access sheet through the URL it carries (agent access 4.4, 4.7) |
///
/// This file is on the read-evidence allowlist (lint L12): Mark as Read builds `ReadEvidence(userAction:)` here.
///
/// ```swift
/// let router = NotificationResponseRouter(routing: .headless(relay), resolver: resolver, submitters: inboxes)
/// let outcome = await router.handle(delivered)    // then call the OS completion handler
/// ```
@MainActor
package final class NotificationResponseRouter {
    /// Where activation goes in this role.
    private let routing: ResponseRouting
    /// Resolves destinations to identifiers.
    private let resolver: any DestinationResolving
    /// Each account's inbox.
    private let submitters: any ResponseSubmitters

    /// A router for one role.
    package init(routing: ResponseRouting, resolver: any DestinationResolving, submitters: any ResponseSubmitters) {
        self.routing = routing
        self.resolver = resolver
        self.submitters = submitters
    }

    /// Handles one response: decodes it, submits its command (awaiting the inbox commit), then activates. Returns
    /// what was done, after which the caller completes the OS handler.
    package func handle(_ delivered: DeliveredResponse) async -> ResponseOutcome {
        let decoded = NotificationResponse.decode(delivered)
        if let target = Self.messageClick(delivered, decoded: decoded) {
            return await carryOut(.activate(target), identifier: delivered.identifier)
        }
        let effect: ResponseEffect
        switch decoded {
        case .dismissed:
            effect = .none
        case .lastState:
            effect = .activate(.lastState)
        case .healthFix(let url), .agentAccess(let url):
            effect = .activate(.url(url))
        case .response(.open(let destination)) where delivered.category == .known(.invite):
            if case .room(let room) = destination.target {
                effect = .activate(.url(ActivationURL(.invitation(destination.account, room))))
            } else {
                effect = Self.opening(destination)
            }
        case .response(let response):
            effect = await Self.effect(of: response, identifier: delivered.identifier, resolver: resolver)
        }
        return await carryOut(effect, identifier: delivered.identifier)
    }

    /// Uses the notification identifier even if macOS no longer supplies the activation payload.
    private static func messageClick(_ delivered: DeliveredResponse, decoded: ResponseDecoding) -> ActivationTarget? {
        guard delivered.action == .defaultClick || delivered.action == .action(.open),
              let parts = try? delivered.identifier.parts, case .event(let room, let event) = parts.subject else { return nil }
        let thread: EventNid?
        if case .response(.open(let named)) = decoded, named.account == parts.account,
           case .event(let namedRoom, let namedEvent, let root) = named.target, namedRoom == room, namedEvent == event {
            thread = root
        } else {
            thread = nil
        }
        let destination = NotificationDestination(account: parts.account, target: .event(room: room, event: event, threadRoot: thread),
                                                  storeTag: parts.storeTag)
        return .url(ActivationURL(.notification(destination)))
    }

    /// The effect of `response` (PN 1.8.7's table): a command when the store resolves its target, otherwise the
    /// destination is opened so the user can act there; nothing is ever silently dropped. A Reply that cannot be
    /// recorded keeps its text (`keepReply`), which the UI role puts back into the conversation's message box.
    package static func effect(
        of response: NotificationResponse, identifier: NotificationIdentifier, resolver: any DestinationResolving
    ) async -> ResponseEffect {
        let origin = CommandOrigin.notificationResponse(identifier)
        switch response {
        case .open(let destination):
            return .activate(.url(ActivationURL(.notification(destination))))
        case .call(let destination, .answer):
            // Answer does what its name says: the window answers the ring's call, not only opens its room (PN 1.8.7).
            return .activate(.url(ActivationURL(.callAction(destination, .answer))))
        case .callBack(let destination):
            // Call Back places the call from the missed call's room, through the same rules as the header's call button.
            return .activate(.url(ActivationURL(.callAction(destination, .callBack))))
        case .reply(let destination, let text):
            // A reply that cannot be recorded is never dropped: its text goes back into the conversation (`keepReply`).
            let reply = UnsentReply(destination: destination, text: text)
            guard let target = await timeline(of: destination, resolver: resolver), let messageType = try? EventType("m.room.message") else {
                return .keepReply(reply)
            }
            let send = SendRoomEventCommand(
                room: target.room, transaction: .generate(), eventType: messageType, content: ReplyContent.text(text, in: target.thread),
                thread: target.thread.sendThread)
            guard let command = try? Command(send, lane: send.queue, origin: origin) else {
                return .keepReply(reply)
            }
            return .submitReply(command, reply)
        case .markRead(let destination, let scope):
            // The conversation's Send Read Receipts switch is kept where a notification's process cannot read it yet, so
            // the rule makes this receipt private whatever the account chose (`ReceiptKindRule`).
            let receipt = ReceiptKindRule.kind(conversation: .unreadable, account: await resolver.receiptKind(of: destination.account))
            let evidence = ReadEvidence(userAction: .notificationAction)
            if case .event(let room, let event, let thread) = destination.target, scope == .event {
                guard case .found(let roomID) = await resolver.room(room, of: destination.account),
                    case .found(let eventID) = await resolver.event(event, of: destination.account)
                else {
                    return opening(destination)
                }
                var markerThread = MarkerThread.main
                if let thread {
                    guard case .found(let root) = await resolver.event(thread, of: destination.account) else {
                        return opening(destination)
                    }
                    markerThread = .thread(root: root)
                }
                let mark = MarkReadCommand(room: roomID, event: eventID, thread: markerThread, receipt: receipt, evidence: evidence)
                return command(mark, lane: .independent, origin: origin, fallback: destination)
            }
            guard let roomNid = destination.target.roomNid, case .found(let roomID) = await resolver.room(roomNid, of: destination.account) else {
                return opening(destination)
            }
            return command(MarkRoomReadCommand(room: roomID, receipt: receipt, evidence: evidence), lane: .independent, origin: origin, fallback: destination)
        case .invite(let destination, let answer):
            guard case .room(let roomNid) = destination.target else {
                return opening(destination)
            }
            let target = ActivationTarget.url(ActivationURL(.invitation(destination.account, roomNid)))
            guard let parts = try? identifier.parts, parts.account == destination.account,
                case .invite(let notifiedRoom, let epoch) = parts.subject, notifiedRoom == roomNid,
                case .found(let room) = await resolver.invitedRoom(roomNid, epoch: epoch, of: destination.account) else {
                return .activate(target)
            }
            let action: MembershipAction =
                switch answer {
                case .accept: .join(via: [])
                case .decline: .leave
                }
            let payload = MembershipCommand(room: room, action: action, answersInvitation: true)
            guard let command = try? Command(payload, lane: .serial(.room(room)), origin: origin) else {
                return .activate(target)
            }
            return answer == .accept ? .submitThenActivate(command, target) : .submit(command)
        case .call(let destination, .decline):
            guard case .call(let roomNid, let invite) = destination.target,
                case .found(let room) = await resolver.room(roomNid, of: destination.account),
                case .found(let call) = await resolver.call(invite: invite, of: destination.account),
                let decline = CallDecline(call)
            else {
                return opening(destination)
            }
            let send = SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .call(call.call), eventType: decline.type, content: decline.content, kind: .callSignal)
            return command(send, lane: send.queue, origin: origin, fallback: destination)
        case .ignoreVerification(let destination):
            guard case .verification(let digest) = destination.target,
                case .found(let flow) = await resolver.verificationFlow(digest, of: destination.account)
            else {
                return opening(destination)
            }
            return command(VerificationCommand.act(flow, .cancel), lane: .independent, origin: origin, fallback: destination)
        }
    }

    /// Submits the effect's command (awaiting the inbox commit) and carries out its activation.
    private func carryOut(_ effect: ResponseEffect, identifier: NotificationIdentifier) async -> ResponseOutcome {
        switch effect {
        case .none:
            return .nothing
        case .activate(let target):
            await activate(target)
            return .activated(target)
        case .submit(let command):
            return await submit(command, then: .none)
        case .submitThenActivate(let command, let target):
            return await submit(command, then: .some(target))
        case .submitReply(let command, let reply):
            guard await record(command) else {
                return await keep(reply, identifier: identifier)
            }
            return .submitted(command.kind)
        case .keepReply(let reply):
            return await keep(reply, identifier: identifier)
        }
    }

    /// Puts a reply that was not recorded back into its conversation: the UI role opens it with the text in its message
    /// box and says it was not sent. The headless role has nowhere safe to keep the text (the UI it launches reads only
    /// the activation row, which holds no message text), so it opens the conversation as before and says so in its log.
    private func keep(_ reply: UnsentReply, identifier: NotificationIdentifier) async -> ResponseOutcome {
        switch routing {
        case .ui(let handler):
            await handler.keep(reply)
            return .replyKept(reply.target)
        case .headless(let relay):
            // The background part keeps the reply in the account's inbox, sealed with the account's key, and the
            // account's process sends it once it can read the conversation (`NotificationReplyCommand`). Only when the
            // inbox cannot take it either (the account's key is locked away) does the conversation open as before.
            if await recordForLater(reply, identifier: identifier) {
                return .submitted(NotificationReplyCommand.kind)
            }
            Log.notifications.error("a notification reply could not be kept in the background part; its conversation opens")
            await relay.relay(reply.target)
            return .activated(reply.target)
        }
    }

    /// Records `reply` in its account's inbox as a `NotificationReplyCommand`, by the store numbers of its notification;
    /// false when the notification names no conversation or the inbox cannot take it.
    private func recordForLater(_ reply: UnsentReply, identifier: NotificationIdentifier) async -> Bool {
        let room: RoomNid
        let event: EventNid?
        let root: EventNid?
        switch reply.destination.target {
        case .event(let roomNid, let eventNid, let rootNid): (room, event, root) = (roomNid, eventNid, rootNid)
        case .room(let roomNid): (room, event, root) = (roomNid, nil, nil)
        case .call, .callBack, .verification, .account: return false
        }
        let payload = NotificationReplyCommand(room: room, event: event, threadRoot: root, text: reply.text, transaction: .generate())
        guard let command = try? Command(payload, lane: .independent, origin: .notificationResponse(identifier)),
            case .submitter(let submitter) = await submitters.submitter(for: reply.destination.account)
        else {
            return false
        }
        do {
            _ = try await submitter.submit(command)
            return true
        } catch {
            Log.notifications.error("a notification reply could not be kept in the inbox: \(cases: error)")
            return false
        }
    }

    /// Records `command` in its account's inbox; false when there is no inbox for it or it refused the command.
    private func record(_ command: Command) async -> Bool {
        guard let account = Self.account(of: command), case .submitter(let submitter) = await submitters.submitter(for: account) else {
            Log.notifications.error("a notification response found no inbox for its account")
            return false
        }
        do {
            _ = try await submitter.submit(command)
            return true
        } catch {
            Log.notifications.error("a notification response could not be recorded: \(cases: error)")
            return false
        }
    }

    /// Records `command` in its account's inbox; when the inbox cannot take it, opens the UI instead so the user
    /// sees what happened (the inbox reports its failure there).
    private func submit(_ command: Command, then target: ActivationTarget?) async -> ResponseOutcome {
        guard let account = Self.account(of: command) else {
            await activate(.lastState)
            return .activated(.lastState)
        }
        guard case .submitter(let submitter) = await submitters.submitter(for: account) else {
            Log.notifications.error("a notification response found no inbox for its account; opening the UI")
            await activate(target ?? .lastState)
            return .activated(target ?? .lastState)
        }
        do {
            _ = try await submitter.submit(command)
        } catch {
            Log.notifications.error("a notification response could not be recorded: \(cases: error)")
            await activate(target ?? .lastState)
            return .activated(target ?? .lastState)
        }
        if let target {
            await activate(target)
            return .submittedThenActivated(command.kind, target)
        }
        return .submitted(command.kind)
    }

    /// Opens the UI.
    private func activate(_ target: ActivationTarget) async {
        switch routing {
        case .ui(let handler): await handler.navigate(to: target)
        case .headless(let relay): await relay.relay(target)
        }
    }

    /// The account a command belongs to: the submitter keys inboxes by account, which the command's origin names
    /// through its notification identifier.
    private static func account(of command: Command) -> AccountKey? {
        guard case .notificationResponse(let identifier) = command.origin else {
            return nil
        }
        let prefix = NotificationIdentifier.versionPrefix
        let text = identifier.rawValue.dropFirst(prefix.count)
        guard let key = text.split(separator: ".", maxSplits: 1).first else {
            return nil
        }
        return try? AccountKey(String(key))
    }

    /// The room and reply timeline of an event or room destination: an event in a thread resolves its root and the
    /// event itself, which the reply's fallback names.
    private static func timeline(of destination: NotificationDestination, resolver: any DestinationResolving) async -> ResolvedTimeline? {
        switch destination.target {
        case .event(let room, let event, let thread):
            guard case .found(let roomID) = await resolver.room(room, of: destination.account) else {
                return nil
            }
            guard let thread else {
                return ResolvedTimeline(room: roomID, thread: .main)
            }
            guard case .found(let root) = await resolver.event(thread, of: destination.account),
                case .found(let notified) = await resolver.event(event, of: destination.account)
            else {
                return nil
            }
            return ResolvedTimeline(room: roomID, thread: .thread(root: root, notified: notified))
        case .room(let room):
            guard case .found(let roomID) = await resolver.room(room, of: destination.account) else {
                return nil
            }
            return ResolvedTimeline(room: roomID, thread: .main)
        case .call, .callBack, .verification, .account:
            return nil
        }
    }

    /// A submit effect, or the destination opened when the command cannot be built.
    private static func command<Payload: CommandPayload>(
        _ payload: Payload, lane: Lane, origin: CommandOrigin, fallback: NotificationDestination
    ) -> ResponseEffect {
        guard let command = try? Command(payload, lane: lane, origin: origin) else {
            return opening(fallback)
        }
        return .submit(command)
    }

    /// Opens `destination`.
    private static func opening(_ destination: NotificationDestination) -> ResponseEffect {
        .activate(.url(ActivationURL(.notification(destination))))
    }

}

/// Where activation goes in one role.
package enum ResponseRouting: Sendable {
    /// The UI role: navigate in-process (the click already activated the UI).
    case ui(any ActivationHandler)
    /// The headless role: the relay opens a fresh UI-role instance on the destination.
    case headless(ActivationRelay)
}

/// What the router did.
package enum ResponseOutcome: Sendable, Equatable {
    /// Nothing (a dismissal).
    case nothing
    /// Opened the UI.
    case activated(ActivationTarget)
    /// Recorded a command of this kind.
    case submitted(CommandKindID)
    /// Recorded a command, then opened the UI.
    case submittedThenActivated(CommandKindID, ActivationTarget)
    /// A Reply that could not be recorded went back into its conversation's message box.
    case replyKept(ActivationTarget)

    /// The outcome as a log line shows it (backbone 7.2, 7.3): the case and the command's kind, never the destination,
    /// whose URL holds account keys, room and event identifiers and, for agent access, a step's secret token.
    package var logName: String {
        switch self {
        case .nothing: "nothing"
        case .activated(let target): "activated(\(target.logName))"
        case .submitted(let kind): "submitted(\(kind.rawValue))"
        case .submittedThenActivated(let kind, let target): "submittedThenActivated(\(kind.rawValue), \(target.logName))"
        case .replyKept(let target): "replyKept(\(target.logName))"
        }
    }
}

extension ActivationTarget {
    /// Which kind of target, for logs.
    var logName: String {
        switch self {
        case .url: "destination"
        case .lastState: "lastState"
        }
    }
}

/// The UI role's in-process navigation (ES): destinations are queued until the store and window are ready.
package protocol ActivationHandler: Sendable {
    /// Navigates to `target` and activates the UI.
    func navigate(to target: ActivationTarget) async
    /// Opens `reply`'s conversation with its text in the message box, saying it was not sent.
    func keep(_ reply: UnsentReply) async
}

extension ActivationHandler {
    /// A handler with no message box opens the conversation.
    package func keep(_ reply: UnsentReply) async {
        await navigate(to: reply.target)
    }
}

/// Each account's inbox as the router reaches it.
package protocol ResponseSubmitters: Sendable {
    /// `account`'s submitter, unavailable when its inbox cannot be opened.
    func submitter(for account: AccountKey) async -> SubmitterLookup
}

/// An account's submitter, or why there is none.
package enum SubmitterLookup: Sendable {
    /// The submitter.
    case submitter(any CommandSubmitter)
    /// No inbox for the account in this process.
    case unavailable
}
