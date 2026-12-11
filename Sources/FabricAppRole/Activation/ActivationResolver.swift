internal import FabricAPI
internal import FabricCore
package import FabricNotify
package import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import os

/// Turns an activation URL into a destination the window can open (PN 1.8.7, N17).
nonisolated package protocol ActivationResolving: Sendable {
    /// The destination `url` names, resolved from the store.
    func destination(of url: ActivationURL) async -> ResolvedActivation
}

/// What an activation URL resolved to.
nonisolated package enum ResolvedActivation: Sendable, Equatable {
    /// A destination of the window.
    case destination(Destination)
    /// Nothing this build can open from the store: the window comes forward as it was.
    case lastState
}

/// The resolver over the account stores (PN 1.8.7): activation URLs carry store nids only (PN 1.7.10), so the room,
/// event and thread are read back through a reader, which works offline and makes no request (N17). A nid the store
/// no longer knows, or a store that cannot be read, opens the last state rather than a wrong place.
///
/// | URL target | Destination |
/// |------------|-------------|
/// | room | the room at its live end |
/// | event | the event, in its thread when it has a root |
/// | call (a click on a ring) | the call, opened |
/// | call, Answer | the call, answered |
/// | call back (a click on a missed call) | the room |
/// | call back, Call Back | the room, where a voice call is placed |
/// | verification, account | Settings › Security, Settings › Accounts |
/// | health fix | Settings › Notifications (where background delivery and the permission are fixed) |
///
/// ```swift
/// let resolver = StoreActivationResolver(readers: runtime.accounts)
/// let resolved = await resolver.destination(of: url)
/// ```
nonisolated package struct StoreActivationResolver: ActivationResolving {
    /// The nid lookups.
    private let lookups: any DestinationResolving

    /// A resolver reading through `readers`.
    package init(readers: any AccountReaders) {
        lookups = StoreDestinationResolver(readers: readers)
    }

    /// A resolver over `lookups`.
    package init(lookups: any DestinationResolving) {
        self.lookups = lookups
    }

    /// The destination of `url`.
    package func destination(of url: ActivationURL) async -> ResolvedActivation {
        switch url.destination {
        case .healthFix:
            return .destination(.settings(.notifications))
        case .agentAccess(.request(let code, _)):
            /* A request notice opens Settings › Agents with the request selected in the apps card (3.24.13); its token
               decides whether the approval sheet opens, which the pane asks the agent-access store. */
            return .destination(.settings(.agents(request: RequestCode(code.text))))
        case .agentAccess(.step), .agentAccess(.operation):
            return .destination(.settings(.agents(request: nil)))
        case .notification(let notification):
            return await destination(of: notification)
        case .invitation(let account, let room):
            guard case .found(let id) = await lookups.room(room, of: account) else { return unresolved() }
            return .destination(.invitation(account, id))
        case .callAction(let notification, let action):
            return await destination(of: notification, acting: action)
        }
    }

    /// The destination of a call notification's button: Answer answers the ring's call, Call Back places a call in the
    /// missed call's room; a button on any other target opens as its notification does.
    private func destination(of notification: NotificationDestination, acting action: NotificationCallAction) async -> ResolvedActivation {
        let account = notification.account
        switch (notification.target, action) {
        case (.call(let room, let invite), .answer):
            guard case .found(let roomID) = await lookups.room(room, of: account), case .found(let call) = await lookups.call(invite: invite, of: account)
            else {
                return unresolved()
            }
            return .destination(.call(account, roomID, call.call, .answer))
        case (.callBack(let room), .callBack):
            guard case .found(let roomID) = await lookups.room(room, of: account) else {
                return unresolved()
            }
            return .destination(.callBack(account, roomID))
        case (.call, .callBack), (.callBack, .answer), (.account, _), (.room, _), (.event, _), (.verification, _):
            return await destination(of: notification)
        }
    }

    /// The destination of a ledger notification's target.
    private func destination(of notification: NotificationDestination) async -> ResolvedActivation {
        let account = notification.account
        switch notification.target {
        case .room(let room), .callBack(let room):
            guard case .found(let roomID) = await lookups.room(room, of: account) else {
                return unresolved()
            }
            return .destination(.room(account, .room(roomID), via: []))
        case .event(let room, let event, let threadRoot):
            if let storeTag = notification.storeTag {
                let target = await lookups.notifiedMessage(room: room, event: event, thread: threadRoot, storeTag: storeTag, of: account)
                switch target {
                case .found(.message(let room, let event, let thread)):
                    return .destination(.event(account, room, event, thread.map { .thread(root: $0) } ?? .main))
                case .found(.unavailable(let room)):
                    return .destination(.unavailableNotifiedMessage(account, room))
                case .unresolvable:
                    return unresolved()
                }
            }
            guard case .found(let roomID) = await lookups.room(room, of: account), case .found(let eventID) = await lookups.event(event, of: account)
            else {
                return unresolved()
            }
            guard let threadRoot else {
                return .destination(.event(account, roomID, eventID, .main))
            }
            guard case .found(let root) = await lookups.event(threadRoot, of: account) else {
                return unresolved()
            }
            return .destination(.event(account, roomID, eventID, .thread(root: root)))
        case .call(let room, let invite):
            guard case .found(let roomID) = await lookups.room(room, of: account), case .found(let call) = await lookups.call(invite: invite, of: account)
            else {
                return unresolved()
            }
            return .destination(.call(account, roomID, call.call, .open))
        case .verification:
            return .destination(.settings(.privacyAndSecurity, account: account))
        case .account:
            return .destination(.settings(.account(account, tab: .accountInformation)))
        }
    }

    /// A target the store cannot resolve opens the last state.
    private func unresolved() -> ResolvedActivation {
        Log.launch.notice("an activation named an item the store cannot resolve; showing the last state")
        return .lastState
    }
}
