internal import FabricAPI
internal import FabricCore
internal import FabricProtocol
package import FabricPresentation
package import FabricNotify
package import FabricSync
internal import FabricStrings
package import FabricUI

/// The gating rules of the Conversation menu's items and of the toolbar's call item (DESIGN.md 3.29, 3.3, CR-W14-24),
/// and the titles of the View menu's items that flip (Show Sidebar or Hide Sidebar, Show Details or Hide Details,
/// 3.29.2), stated once as pure functions of the window's facts, so the menu, its validation, the toolbar and the
/// hidden-key answer read one rule.
///
/// Hidden (owner decision 15) is for a fact that says the action cannot work: a guest's tags and alerts, a call fact
/// that fails, an older server for Jump to Date…, a held conversation for every joined-room item. Disabled is only for a
/// temporary state: no joined conversation shown (none, a preview, an invite), a read still loading, a call under way.
/// View's space items follow the rail: one per space, titled with its name, up to five.
///
/// ```swift
/// let rules = ConversationMenuRules(window: facts)
/// item.isHidden = rules.appearance(of: .action(.togglePin)) == .absent
/// ```
package struct ConversationMenuRules {
    /// The window's facts.
    package let facts: WindowMenuFacts

    /// The rules over `facts`.
    package init(facts: WindowMenuFacts) {
        self.facts = facts
    }

    /// How `item` appears; `presence` answers the registered responders' `FabricMenuVisibility`.
    package func appearance(of item: MenuBarItem, presence: (FabricMenuAction) -> FabricMenuPresence) -> MenuItemAppearance {
        switch item {
        case .tags:
            return tagItemsShown ? .shown : .absent
        case .space(let slot):
            guard facts.spaces.indices.contains(slot.rawValue - 1) else {
                return .absent
            }
            return .titled(facts.spaces[slot.rawValue - 1])
        case .favourite(let place):
            guard facts.favourites.indices.contains(place.rawValue - 1) else {
                return .absent
            }
            return .titled(facts.favourites[place.rawValue - 1])
        case .action(let action):
            return appearance(of: action, presence: presence)
        }
    }

    /// How the item of `action` appears.
    private func appearance(of action: FabricMenuAction, presence: (FabricMenuAction) -> FabricMenuPresence) -> MenuItemAppearance {
        switch action {
        case .togglePin:
            guard tagItemsShown else {
                return .absent
            }
            return .titled(joinedTags?.contains(.favourite) == true ? L10n.menuUnpin() : L10n.menuPin())
        case .toggleLowPriority:
            guard tagItemsShown else {
                return .absent
            }
            return .titled(joinedTags?.contains(.lowPriority) == true ? L10n.menuRemoveFromLowPriority() : L10n.menuMoveToLowPriority())
        case .toggleAlerts:
            guard facts.capabilities.availability(of: .setRoomNotificationLevel) == .offered, !isHeld else {
                return .absent
            }
            guard case .joined(let joined) = facts.conversation, case .read(.muted) = joined.alerts else {
                return .titled(L10n.menuHideAlerts())
            }
            return .titled(L10n.menuShowAlerts())
        case .toggleRead:
            guard !isHeld else {
                return .absent
            }
            guard case .joined = facts.conversation, facts.read == .read else {
                return .titled(L10n.menuMarkAsRead())
            }
            return .titled(L10n.menuMarkAsUnread())
        case .verifyPerson:
            guard !isHeld, case .joined = facts.conversation, let person = facts.person,
                facts.capabilities.availability(of: .verifyOtherDevice) == .offered
            else {
                return .absent
            }
            return .titled(L10n.menuVerifyPerson(name: UserText(person)))
        case .toggleListPane:
            return .titled(facts.panes.listPaneShown ? L10n.menuHideSidebar() : L10n.menuShowSidebar())
        case .toggleDetails:
            return .titled(facts.panes.detailsOpen ? L10n.menuHideDetails() : L10n.menuShowDetails())
        case .startVideoCall, .startVoiceCall, .shareMyScreen:
            return placingItemsShown ? .shown : .absent
        case .jumpToDate:
            guard !isHeld, facts.capabilities.availability(of: .jumpToDate) == .offered, advertisesJumpToDate else {
                return .absent
            }
            return .shown
        case .leaveConversation:
            return isHeld ? .absent : .shown
        case .forgetConversation:
            // 3.4.6: a server that forgets with the leave, kick or ban leaves nothing to forget.
            guard isHeld, facts.capabilities.availability(of: .forget) == .offered, !facts.capabilities.policy.forgetsOnLeave else {
                return .absent
            }
            return presence(action) == .shown && facts.registered(action) ? .shown : .absent
        case .removeFromList:
            guard isHeld else {
                return .absent
            }
            return presence(action) == .shown && facts.registered(action) ? .shown : .absent
        case .reply, .replyInThread, .tapback, .editLastMessage:
            guard !isHeld, facts.messageSends.allows(action) else {
                return .absent
            }
            return presence(action) == .absent ? .absent : .shown
        case .contactServerSupport:
            return presence(action) == .absent ? .absent : .shown
        default:
            return .shown
        }
    }

    /// Whether `command` is enabled, for the commands the shell answers whose rule is 3.29's.
    package func isEnabled(_ command: MenuCommand) -> Bool {
        switch command {
        case .togglePin, .toggleLowPriority:
            return tagItemsShown && joinedTags != nil
        case .toggleAlerts:
            guard case .joined(let joined) = facts.conversation, case .read = joined.alerts else {
                return false
            }
            return facts.capabilities.availability(of: .setRoomNotificationLevel) == .offered
        case .startVideoCall, .startVoiceCall, .shareMyScreen:
            guard placingItemsShown, facts.connection == .online, case .none = facts.calls else {
                return false
            }
            if case .joined = facts.conversation {
                return true
            }
            return false
        default:
            return true
        }
    }

    /// The toolbar's call item [D26] (3.29's call states).
    package var callItem: CallToolbarItem {
        guard case .joined(let joined) = facts.conversation else {
            return .hidden
        }
        if case .inThisConversation(let state) = facts.calls {
            switch state {
            case .ringingForUser(let response):
                // Join is the ring's answer as `RingResponse` offers it, the rule the ring mirror and Window › Answer Call
                // read: disabled offline, and absent where the room refuses the answer or the account cannot send.
                switch response.answer {
                case .enabled: return .join(JoinItem(purpose: .answer, enablement: .enabled))
                case .disabled: return .join(JoinItem(purpose: .answer, enablement: .disabled))
                case .pending: return .hidden
                case .absent:
                    guard facts.capabilities.availability(of: .placeCall) == .offered, case .placeable = joined.placing else {
                        return .hidden
                    }
                    return .menu(.disabled)
                }
            case .underWay:
                return .join(JoinItem(purpose: .showCall, enablement: .enabled, video: facts.callHasVideo))
            }
        }
        guard facts.capabilities.availability(of: .placeCall) == .offered, case .placeable = joined.placing else {
            return .hidden
        }
        if case .elsewhere = facts.calls {
            return .menu(.disabled)
        }
        return .menu(facts.connection == .online ? .enabled : .disabled)
    }

    /// Whether the tag items (Pin, Move to Low Priority, Tags ›) are drawn: a full account, and no held conversation.
    private var tagItemsShown: Bool {
        facts.capabilities.availability(of: .tagRoom) == .offered && !isHeld
    }

    /// Whether the placing items are drawn: the account may place calls; with a conversation shown, it is joined and
    /// 3.29's placing fact holds; with none shown they are drawn, disabled.
    private var placingItemsShown: Bool {
        guard facts.capabilities.availability(of: .placeCall) == .offered else {
            return false
        }
        switch facts.conversation {
        case .none: return true
        case .joined(let joined):
            if case .placeable = joined.placing {
                return true
            }
            return false
        case .invited, .held: return false
        }
    }

    /// The shown joined conversation's tags; nil when no joined conversation is shown.
    private var joinedTags: StoredRoomTags? {
        guard case .joined(let joined) = facts.conversation else {
            return nil
        }
        return joined.tags
    }

    /// Whether the shown conversation is held: the account's membership is `leave` or `ban`.
    private var isHeld: Bool {
        if case .held = facts.conversation {
            return true
        }
        return false
    }

    /// Whether the server advertises v1.6 or later (`room_event_by_timestamp.yaml`; the unstable feature alone does not
    /// count, since Fabric sends only the stable path).
    private var advertisesJumpToDate: Bool {
        guard case .known(let versions) = facts.capabilities.versions else {
            return false
        }
        return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 6))
    }
}

/// What the window knows when a menu opens.
package struct WindowMenuFacts {
    /// The account's capabilities.
    package let capabilities: AccountCapabilities
    /// The shown conversation.
    package let conversation: MenuConversation
    /// The account's calls.
    package let calls: AccountCallActivity
    /// Whether the account is online.
    package let connection: MenuConnection
    /// Whether a responder is registered for an action.
    package let registered: (FabricMenuAction) -> Bool
    /// Whether the shown conversation's call under way has negotiated video, so its header button draws `video.fill`.
    package let callHasVideo: Bool
    /// The shown conversation's read state, which Mark as Read or Unread's title follows.
    package let read: ShownReadState
    /// The name of the one-to-one conversation's person, whom Verify… names; nil elsewhere.
    package let person: String?
    /// The names of the rail's spaces in its order, which View's space items take (3.29.2: fewer spaces, fewer items).
    package let spaces: [String]
    /// Whether the room's power rules let the account send the events the message items send (3.29.4).
    package let messageSends: MessageSends
    /// The names of the Favourites section's conversations in the list's order, which the Go to Favourite items take
    /// (3.29.3: the first nine, fewer favourites giving fewer items).
    package let favourites: [String]
    /// What the window's panes show, which View › Show Sidebar and Show Details are titled by.
    package let panes: MenuPanes

    /// Facts of a window.
    package init(
        capabilities: AccountCapabilities, conversation: MenuConversation, calls: AccountCallActivity, connection: MenuConnection,
        registered: @escaping (FabricMenuAction) -> Bool, callHasVideo: Bool = false, panes: MenuPanes = MenuPanes(), read: ShownReadState = .unknown,
        person: String? = nil, spaces: [String] = [], favourites: [String] = [], messageSends: MessageSends = MessageSends()
    ) {
        self.favourites = favourites
        self.messageSends = messageSends
        self.capabilities = capabilities
        self.conversation = conversation
        self.calls = calls
        self.connection = connection
        self.registered = registered
        self.callHasVideo = callHasVideo
        self.read = read
        self.person = person
        self.spaces = spaces
        self.panes = panes
    }
}

/// Whether the shown room's power rules let the account send what the message items send (DESIGN.md 3.29.4): Reply,
/// Reply in Thread and Edit Last Message send a message, Add Reaction… a reaction, each read for the type on the wire.
/// An item whose send the rules refuse is hidden, since its fact says the action cannot work (owner decision 15); one
/// whose answer is not known yet stays, as the server decides.
nonisolated package struct MessageSends: Sendable, Equatable {
    /// Whether the rules refuse sending a message (`m.room.message`).
    package let messageRefused: Bool
    /// Whether the rules refuse sending a reaction (`m.reaction`).
    package let reactionRefused: Bool

    /// Sends as read; by default nothing is refused.
    package init(messageRefused: Bool = false, reactionRefused: Bool = false) {
        self.messageRefused = messageRefused
        self.reactionRefused = reactionRefused
    }

    /// Whether the item of `action` may show.
    func allows(_ action: FabricMenuAction) -> Bool {
        switch action {
        case .tapback: !reactionRefused
        case .reply, .replyInThread, .editLastMessage: !messageRefused
        default: true
        }
    }
}

/// What the window's panes show as the View menu opens (DESIGN.md 3.29.2: titles that flip keep one item and one
/// selector): the list pane, which Show Sidebar collapses while it shows, and the details, which Show Details closes
/// while they are open or opening.
nonisolated package struct MenuPanes: Sendable, Equatable {
    /// Whether the list pane shows, so the item reads Hide Sidebar: never while the sign-in page covers the window's
    /// content, which hides the list with the rest of the shell.
    package let listPaneShown: Bool
    /// Whether the details are open or opening, so the item reads Hide Details.
    package let detailsOpen: Bool

    /// The panes from their facts; by default the list pane shows and no details are open, as a window opens.
    package init(listPaneShown: Bool = true, detailsOpen: Bool = false) {
        self.listPaneShown = listPaneShown
        self.detailsOpen = detailsOpen
    }
}

/// The shown conversation, as the menu reads it.
nonisolated package enum MenuConversation: Sendable, Equatable {
    /// None is selected (or its facts are not read yet).
    case none
    /// A joined conversation.
    case joined(JoinedConversationFacts)
    /// An invite: the user may still join.
    case invited
    /// A held conversation: the account's membership is `leave` or `ban`.
    case held
}

/// The facts of a joined conversation.
nonisolated package struct JoinedConversationFacts: Sendable, Equatable {
    /// Its stored tags.
    package let tags: StoredRoomTags
    /// Whether a call can be placed there.
    package let placing: CallPlacing
    /// Its notification setting.
    package let alerts: AlertsReading
    /// Its notification state as read (its own setting and its default level), which the header's bell opens the
    /// notification level menu of (DESIGN.md 3.13.4); nil before the first read.
    package let notifications: RoomNotificationState?

    /// The facts of a joined conversation.
    package init(tags: StoredRoomTags, placing: CallPlacing, alerts: AlertsReading, notifications: RoomNotificationState? = nil) {
        self.tags = tags
        self.placing = placing
        self.alerts = alerts
        self.notifications = notifications
    }
}

/// The room's notification state, while its first read runs and after.
nonisolated package enum AlertsReading: Sendable, Equatable {
    /// The first read has not ended.
    case loading
    /// Read.
    case read(AlertsSetting)
}

/// Whether a room's alerts are hidden.
nonisolated package enum AlertsSetting: Sendable, Equatable {
    /// Its rule mutes it.
    case muted
    /// It alerts.
    case alerting
}

/// The account's calls, as 3.29's call states read them.
nonisolated package enum AccountCallActivity: Sendable, Equatable {
    /// No call rings, connects or is live.
    case none
    /// A call of the shown conversation.
    case inThisConversation(ShownCallState)
    /// A call of another conversation.
    case elsewhere
}

/// A call of the shown conversation.
nonisolated package enum ShownCallState: Sendable, Equatable {
    /// It rings for the user; Join answers it as the ring's `RingResponse` offers.
    case ringingForUser(RingResponse)
    /// It rings for the peer, connects or is live.
    case underWay
}

/// Whether the account is online.
nonisolated package enum MenuConnection: Sendable, Equatable {
    /// Online, or not known to be offline.
    case online
    /// Offline.
    case offline
}
