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
/// | Reply | DC's send in the room, in the notification's thread (N19) |
/// | Mark as Read | DC's mark-read at the notified event, or the whole room for a summary, with `userAction` evidence |
/// | Accept / Decline invite | DC's join or leave |
/// | Answer call, Call Back | open the call destination |
/// | Decline call | ES's reject through DC's room send on the call's lane, without opening a window (V5) |
/// | Ignore verification | EI's cancel of the flow |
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
        let effect: ResponseEffect
        switch NotificationResponse.decode(delivered) {
        case .dismissed:
            effect = .none
        case .lastState:
            effect = .activate(.lastState)
        case .healthFix(let url):
            effect = .activate(.url(url))
        case .response(let response):
            effect = await Self.effect(of: response, identifier: delivered.identifier, resolver: resolver)
        }
        return await carryOut(effect)
    }

    /// The effect of `response` (PN 1.8.7's table): a command when the store resolves its target, otherwise the
    /// destination is opened so the user can act there; nothing is ever silently dropped.
    package static func effect(
        of response: NotificationResponse, identifier: NotificationIdentifier, resolver: any DestinationResolving
    ) async -> ResponseEffect {
        let origin = CommandOrigin.notificationResponse(identifier)
        switch response {
        case .open(let destination), .call(let destination, .answer), .callBack(let destination):
            return .activate(.url(ActivationURL(.notification(destination))))
        case .reply(let destination, let text):
            guard let target = await timeline(of: destination, resolver: resolver), let messageType = try? EventType("m.room.message") else {
                return opening(destination)
            }
            let send = SendRoomEventCommand(
                room: target.room, transaction: .generate(), eventType: messageType, content: ReplyContent.text(text),
                thread: target.threadRoot.map { SendThread.thread(root: $0) } ?? .main)
            return command(send, lane: send.queue, origin: origin, fallback: destination)
        case .markRead(let destination, let scope):
            let receipt = await resolver.receiptKind(of: destination.account)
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
            guard let roomNid = destination.target.roomNid, case .found(let room) = await resolver.room(roomNid, of: destination.account) else {
                return opening(destination)
            }
            let action: MembershipAction =
                switch answer {
                case .accept: .join(via: [])
                case .decline: .leave
                }
            return command(MembershipCommand(room: room, action: action), lane: .serial(.room(room)), origin: origin, fallback: destination)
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
    private func carryOut(_ effect: ResponseEffect) async -> ResponseOutcome {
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
            Log.notifications.error("a notification response could not be recorded: \(String(describing: error), privacy: .public)")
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

    /// The room and thread root of an event or room destination.
    private static func timeline(of destination: NotificationDestination, resolver: any DestinationResolving) async -> ResolvedTimeline? {
        switch destination.target {
        case .event(let room, _, let thread):
            guard case .found(let roomID) = await resolver.room(room, of: destination.account) else {
                return nil
            }
            guard let thread else {
                return ResolvedTimeline(room: roomID, threadRoot: nil)
            }
            guard case .found(let root) = await resolver.event(thread, of: destination.account) else {
                return nil
            }
            return ResolvedTimeline(room: roomID, threadRoot: root)
        case .room(let room):
            guard case .found(let roomID) = await resolver.room(room, of: destination.account) else {
                return nil
            }
            return ResolvedTimeline(room: roomID, threadRoot: nil)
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
}

/// The UI role's in-process navigation (ES): destinations are queued until the store and window are ready.
package protocol ActivationHandler: Sendable {
    /// Navigates to `target` and activates the UI.
    func navigate(to target: ActivationTarget) async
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

/// A resolved room and thread.
private struct ResolvedTimeline: Sendable {
    /// The room.
    let room: RoomId
    /// The thread root, absent for the main timeline.
    let threadRoot: EventId?
}

/// The event that declines a ring: `m.call.reject` for version 1 and later, `m.call.hangup` for version 0, which
/// has no reject (spec "Call Events", V5).
private struct CallDecline: Sendable {
    /// The event type.
    let type: EventType
    /// The content.
    let content: JSONObject

    /// The decline of `call`, absent only when the event type cannot be named (never for these constants).
    init?(_ call: RingingCall) {
        switch call.level {
        case .current:
            guard let type = try? EventType("m.call.reject") else {
                return nil
            }
            self.type = type
            content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: .string(call.call.rawValue)),
                JSONObject.Member(key: "party_id", value: .string(CallPartyID.random().rawValue)), JSONObject.Member(key: "version", value: "1"),
            ])
        case .legacy:
            guard let type = try? EventType("m.call.hangup") else {
                return nil
            }
            self.type = type
            content = JSONObject(members: [JSONObject.Member(key: "call_id", value: .string(call.call.rawValue)), JSONObject.Member(key: "version", value: 0)])
        }
    }
}

/// The room of a notification's destination, as the router reads it.
extension DestinationTarget {
    /// The room a target names, absent for verification and account targets.
    fileprivate var roomNid: RoomNid? {
        switch self {
        case .room(let room), .event(let room, _, _), .call(let room, _), .callBack(let room): room
        case .verification, .account: nil
        }
    }
}
