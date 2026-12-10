package import AppKit
package import FabricComponents
package import FabricAPI
package import FabricPresentation
package import FabricCore
internal import FabricStore
internal import FabricSync

/// What a message row's interaction controls ask for (DESIGN.md C49 to C54): the pills, the hover bar's emoji and Add
/// Reaction, the replies bar and a reply's context and quote. The row hands them to the timeline, which hands them to
/// the app with the timeline they came from.
nonisolated package enum RowInteraction: Sendable, Equatable {
    /// Toggle the account's reaction with this key (`RoomActions.toggleReaction`): take it back when given, add it
    /// otherwise.
    case toggleReaction(String)
    /// Open the reaction picker for the row.
    case addReaction
    /// Open the row's thread in the thread card.
    case openThread
    /// Scroll to the original of the row's rich reply and flash it, or open the thread card at it.
    case showOriginal(EventId)
    /// Vote in the row's poll with these selections, the whole vote as it then stands (empty takes the vote back,
    /// MSC3381): a click on an answer or a VoiceOver vote action, never hover, selection or a click that only brings
    /// Fabric forward (DESIGN C44).
    case vote([String])
    /// Open a link preview's picture in the media viewer (DESIGN.md C71): a click on the card's image.
    case openLinkPicture(MediaItem)
    /// Open Poll Details for the row's poll (DESIGN C44): its message menu's item, or a click on an answer's voters.
    case pollDetails
    /// Open the compact profile card from the sender's picture.
    case openProfileCard(UserId)
}

extension TimelineActionHandling {
    /// An interaction on `item` of `timeline`; a handler that has no interactions ignores it.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {}
}

extension TimelineRowHandling {
    /// A handler that shows no timeline of its own has none.
    package var shownTimeline: TimelineKey? { nil }
    /// Load or Try Again on a picture tile; a handler that loads no pictures ignores it.
    package func retryMedia(of item: TimelineItem) {}
    /// A hover card asked for or withdrawn with no delay of the handler's own: the request waits until a test says the
    /// delay has passed (`HoverCard.showPending`).
    package func hoverCard(_ content: HoverCardContent?, over view: NSView) {
        HoverCards.immediate(content, view)
    }
    /// An interaction on `item`; a handler that has no interactions ignores it.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {}
    /// The pointer entered or left `row`, or it became or stopped being keyboard-selected.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {}
    /// The last section of `item`'s More actions menu; a handler that reads no store adds nothing.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {}
    /// A secondary click on `row`; a handler that shows no card leaves the system's menu.
    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool { false }
    /// A handler with no card lets the row's context menu show as the system's.
    package func openContextMenu(_ menu: NSMenu, of row: TimelineRowView, at point: NSPoint) -> Bool { false }
    /// A row's system context menu opened; a handler that follows no room's rules lets it stay as it opened.
    package func messageMenuOpened(_ growth: MessageMenuGrowth) {}
    /// That menu closed.
    package func messageMenuClosed(_ growth: MessageMenuGrowth) {}
    /// The pointer entered `row`; a handler with no hover bar lets the row take the hover.
    package func pointerEntered(_ row: TimelineRowView, at point: CGPoint) { row.setHovering(true) }
    /// The pointer left `row`; a handler with no hover bar lets the row drop the hover.
    package func pointerLeft(_ row: TimelineRowView, at point: CGPoint) { row.setHovering(false) }
    /// The pointer moved inside `row`; a handler with no hover bar has nothing to decide.
    package func pointerMoved(in row: TimelineRowView, to point: CGPoint) {}
    /// Opens a preview's link; a handler that opens nothing ignores it.
    package func openPreview(_ url: PreviewURL, on item: TimelineItem) {}
    /// Hides a preview; a handler that keeps no previews ignores it.
    package func hidePreview(_ url: PreviewURL, on item: TimelineItem) {}
}

/// The hover bar's cells for one row (DESIGN.md C51, D20): absent where the person may not take the action on that message
/// in that place (owner decision 15; Forward where no conversation qualifies), disabled while the room's facts are unknown
/// or the message has no event ID yet. Every message of one kind and the same rights gets the same cells (the owner's
/// report of 2026-11-24): a message of the account's still shown as its echo gets the cells it gets once stored, drawn
/// disabled until its stored event replaces the echo (an echo's row names no event).
nonisolated package enum HoverBarCells {
    /// The cells of `item` in `context`, the first three of `recents` (`RecentReactions.list`) the row offers as its
    /// emoji: a key the account gave and may not take back is left out (C49), matched as the relations index groups
    /// keys, so "❤" and "❤️" are one.
    package static func cells(for item: TimelineItem, context: TimelineRowContext, recents: [String] = []) -> (cells: [TimelineHoverBar.Cell], disabled: Set<TimelineHoverBar.Cell>) {
        guard offersBar(item) else {
            return ([], [])
        }
        // Slack's deleted root offers its thread and More in the conversation, Add to-do left out.
        if isDeletedRoot(item) {
            return context.thread == .main ? ([.replyToThread, .more], []) : ([], [])
        }
        var cells: [TimelineHoverBar.Cell] = []
        var disabled: Set<TimelineHoverBar.Cell> = []
        let gating = ReactionGating.of(context)
        // A stored event, whatever its row is named (an own message is named by its transaction, DC 12.6).
        let sent = item.shownEvent != nil
        let reactions = TimelineRowHeader.header(of: item.content)?.reactions ?? []
        let actions = barActions(of: item, in: context)
        if actions.contains(.react), gating.adding != .denied {
            let leftOut = Set(reactions.filter { reaction in
                if case .reacted = reaction.own, gating.takingBack != .allowed { true } else { false }
            }.map { ReactionKey.grouping($0.key) })
            // Slack's thread pane offers no quick reactions, only Add Reaction.
            let quick = context.thread == .main ? 3 : 0
            for key in recents.filter({ !leftOut.contains(ReactionKey.grouping($0)) }).prefix(quick) {
                cells.append(.emoji(key))
                if gating.adding == .unknown || !sent {
                    disabled.insert(.emoji(key))
                }
            }
            cells.append(.addReaction)
            if gating.adding == .unknown || !sent {
                disabled.insert(.addReaction)
            }
        }
        // Slack's cells keep Slack's places (`message-actions/001`): Reply in Thread, then Forward; Matrix's Reply takes
        // the place of Slack's Save, which Fabric does not have, before More.
        let sending = sendPermission(context)
        if actions.contains(.replyInThread), context.thread == .main, sending != .denied {
            cells.append(.replyInThread)
            if sending == .unknown || !sent {
                disabled.insert(.replyInThread)
            }
        }
        // Forward… sends nothing to this room: it is absent only when no conversation qualifies, which `available` decides.
        if actions.contains(.forward) {
            cells.append(.forward)
            if !sent {
                disabled.insert(.forward)
            }
        }
        if actions.contains(.reply), sending != .denied {
            cells.append(.reply)
            if sending == .unknown || !sent {
                disabled.insert(.reply)
            }
        }
        cells.append(.more)
        return (cells, disabled)
    }

    /// The actions the bar draws its cells from: the row's own (`TimelineRowAction.available`); for a message of the
    /// account's still shown as its echo (queued, waiting, uploading, sending or sent), those the same message offers once
    /// stored, as far as the person may take them here: Reply, React, Reply in Thread in the main timeline and, for text,
    /// Forward…, which a stored picture or file does not offer.
    static func barActions(of item: TimelineItem, in context: TimelineRowContext) -> [TimelineRowAction] {
        guard case .outgoing(let echo) = item.content else {
            return TimelineRowAction.available(for: item, in: context)
        }
        let stored: [TimelineRowAction] = echo.kind == .media ? [.reply, .react, .replyInThread] : [.reply, .react, .replyInThread, .forward]
        return stored.filter { action in
            guard action != .replyInThread || context.thread == .main else {
                return false
            }
            return TimelineRowAction.permits(
                action, own: true, capabilities: context.capabilities, room: context.room, forwarding: context.forwarding, thread: context.thread)
        }
    }

    /// The emoji of `cells` the account already gave on `item`, which the bar draws pressed and a click takes back
    /// (C51), matched as the relations index groups keys.
    package static func given(_ cells: [TimelineHoverBar.Cell], on item: TimelineItem) -> Set<String> {
        let own = Set((TimelineRowHeader.header(of: item.content)?.reactions ?? []).filter { $0.own != .none }.map { ReactionKey.grouping($0.key) })
        return Set(cells.compactMap { cell in
            if case .emoji(let key) = cell, own.contains(ReactionKey.grouping(key)) { key } else { nil }
        })
    }

    /// Whether `item`'s row has a hover bar: messages, media, locations, polls, placeholders of messages and a deleted
    /// thread root do; system rows, dividers, the New line, gaps and failed messages do not (their fixes are the failure
    /// glyph's menu).
    package static func offersBar(_ item: TimelineItem?) -> Bool {
        guard let item else {
            return false
        }
        switch item.content {
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable, .fromUnverifiedDevice:
            return true
        case .redacted:
            return isDeletedRoot(item)
        case .outgoing(let echo):
            switch echo.phase {
            case .failed, .blocked, .withdrawn: return false
            case .queued, .waiting, .uploading, .sending, .sent: return true
            }
        case .call, .verificationRequest, .stateChange, .collapsedRun, .unsupported, .gap, .windowEdge, .boundary, .daySeparator, .readMarker:
            return false
        }
    }

    /// Whether `item` is a deleted message kept for its thread's replies (Slack's tombstone), the one deleted message
    /// the transcript shows unless Settings shows them all.
    package static func isDeletedRoot(_ item: TimelineItem) -> Bool {
        guard case .redacted(let header) = item.content, case .root = header.thread else {
            return false
        }
        return true
    }

    /// Whether the account may send a message in the room (membership `join`, the level of the type on the wire, not an
    /// upgraded room), which Reply and Reply in Thread follow.
    static func sendPermission(_ context: TimelineRowContext) -> ReactionPermission {
        guard case .read(let capabilities) = context.room, let type = try? EventType("m.room.message") else {
            return .unknown
        }
        return switch capabilities.send(type) {
        case .allowed: .allowed
        case .denied: .denied
        case .unknown: .unknown
        }
    }
}
