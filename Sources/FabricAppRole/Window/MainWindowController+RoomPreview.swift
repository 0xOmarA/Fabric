internal import AppKit
internal import FabricCore
internal import FabricAccount
internal import FabricStore
internal import FabricRuntime
internal import FabricNet
internal import FabricAPI
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// The unjoined room preview shares the window's conversation card with the directory.
extension MainWindowController {
    /// Whether the account may open a preview for an unjoined room.
    func mayPreview(in session: AccountSession) -> Bool {
        session.capabilities.availability(of: .preview) == .offered
    }

    /// Presents a read-only preview. Only the page's action or a confirmed join link can change membership. `address` is
    /// what the person asked for when `target` is the ID it resolved to, said if the lookup fails.
    func presentRoomPreview(
        _ target: RoomOrAlias, via: [ServerName], in session: AccountSession, intent: LinkIntent = .open, listed: PublicRoomSummary? = nil,
        address: RoomOrAlias? = nil
    ) {
        if self.session !== session, !show(session: session, restoring: true) { return }
        guard session.drawsInWindow else { return }
        let model = session.surface.makeRoomPreview()
        let offers = RoomPreviewOffers(
            mayJoin: session.capabilities.availability(of: .joinRoom) == .offered,
            mayKnock: session.capabilities.availability(of: .knock) == .offered)
        let page = RoomPreviewPageController(model: model, photos: session.avatars, offers: offers)
        page.requestedAddress = address?.rawValue
        page.showAsk = { [presentation = parts.presentation] in presentation.showPopover($0, from: $1) }
        page.resolveOffer = { _ in .nothing }
        page.close = { [weak self] in self?.leaveRoomBrowserPage() }
        page.join = { [weak self, weak session, weak page] preview in
            guard let self, let session, let page else { return }
            self.joinFromPreview(preview, page: page, via: via, in: session)
        }
        page.askToJoin = { [weak self, weak session, weak page] preview, message in
            guard let self, let session, let page else { return }
            self.knockFromPreview(preview, page: page, via: via, message: message, in: session)
        }

        let fallback = listed.map { room in
            let membership: RoomPreviewMembership? = switch directoryPage?.model.offer(for: room) {
            case .requestSent?: .knocked
            case .banned?: .banned
            case .joined?: .joined
            default: nil
            }
            return RoomPreviewSummary(
                id: room.id, name: room.name, topic: room.topic, alias: room.alias, joinedMembers: Int64(room.memberCount),
                worldReadable: room.worldReadable, guestsCanJoin: room.guestsCanJoin == true, avatar: nil, joinRule: room.joinRule,
                allowedRooms: [], roomType: nil, roomVersion: nil, membership: membership)
        }
        mountRoomBrowser(.preview(page), in: session)
        model.open(target, via: via, listed: fallback)
        followPreviewSummary(of: page, in: session, confirm: intent == .join)
    }

    /// Reads local membership and server capabilities once per changed summary. A new peek event does not change entry offers.
    private func followPreviewSummary(
        of page: RoomPreviewPageController, in session: AccountSession, confirm: Bool, previous: RoomPreviewSummary? = nil
    ) {
        guard roomPreviewPage === page else { return }
        let observedSummary: RoomPreviewSummary?
        if case .showing(let preview) = page.model.state {
            observedSummary = preview.summary
        } else {
            observedSummary = nil
        }
        // The page is found again by its identity on the main actor, so no page reference is sent across the
        // observation's callback.
        let followed = ObjectIdentifier(page)
        let state = withObservationTracking { page.model.state } onChange: { [weak self, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak session] in
                    guard let self, let session, let page = self.roomPreviewPage, ObjectIdentifier(page) == followed else { return }
                    self.followPreviewSummary(of: page, in: session, confirm: confirm && observedSummary == nil, previous: observedSummary)
                }
            }
        }
        guard case .showing(let preview) = state, preview.summary != previous else { return }
        readPreviewOffer(for: preview, of: page, in: session, confirm: confirm && previous == nil)
    }

    /// Reads the server’s advertised room versions and the account’s relevant membership.
    private func readPreviewOffer(for preview: UnjoinedRoomPreview, of page: RoomPreviewPageController, in session: AccountSession, confirm: Bool) {
        let summary = preview.summary
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let capabilities = session.capabilities.current
        let offers = page.offers
        page.resolveOffer = { _ in .nothing }
        session.ui.spawn { [weak self, weak page, weak session] _ in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in
                let server = try ServerFactsRecord.read(in: snapshot)
                let facts = RoomFacts(account: user)
                var joined: Set<RoomId> = []
                for room in summary.allowedRooms {
                    if case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) { joined.insert(room) }
                }
                return (server.values, joined, try facts.ownMembership(of: summary.id, in: snapshot))
            }.value
            guard let self, let page, let session, self.roomPreviewPage === page,
                  case .showing(let shown) = page.model.state, shown.summary == summary else { return }
            let membership = stored?.2
            let facts = SuccessorFacts(
                access: capabilities.tokenAccess, server: user.server, versions: capabilities.versions,
                roomVersions: stored.map { ServerRoomVersions.from($0.0.capabilities) } ?? .unknown(.notYetLoaded), summary: .read(summary),
                guestAccess: summary.guestsCanJoin ? .allowsGuests : .refusesGuests, joinedRooms: stored?.1 ?? [], namedRooms: [])
            let offer: RoomPreviewOffer
            switch membership {
            case .known(.joined)?: offer = .nothing
            case .known(.banned)?: offer = .caption(FormsCopy.banned)
            case .known(.knocked)?: offer = .caption(FormsCopy.requestSent)
            case .known(.invited)?: offer = Self.previewOffer(preview, invited: true, offers: offers, facts: facts)
            default: offer = Self.previewOffer(preview, invited: false, offers: offers, facts: facts)
            }
            page.resolveOffer = { current in current.summary == summary ? offer : .nothing }
            if confirm, let window = self.window { self.askToJoinLinked(summary, offer: offer, page: page, on: window, in: session) }
        }
    }

    /// Resolves the preview’s single action from the same entry rules used for room upgrades.
    private static func previewOffer(
        _ preview: UnjoinedRoomPreview, invited: Bool, offers: RoomPreviewOffers, facts: SuccessorFacts
    ) -> RoomPreviewOffer {
        let summary = preview.summary
        if summary.membership == .knocked { return .caption(FormsCopy.requestSent) }
        switch preview.action {
        case .alreadyJoined, .banned: return offers.offer(for: preview.action)
        default: break
        }
        let gate = SuccessorGate.joinConditions(summary, facts: facts)
        if case .caption(.versionUnsupported) = gate { return .caption(L10n.roomPreviewNotAllowed()) }
        if case .guest = facts.access, !summary.guestsCanJoin { return .caption(FormsCopy.guestsNotAllowed) }
        if invited || preview.action == .acceptInvite { return offers.offer(for: .acceptInvite) }
        switch gate {
        case .join:
            if case .joinRestricted = preview.action, summary.allowedRooms.isEmpty { return .caption(FormsCopy.needsInvitation) }
            return offers.offer(for: .join)
        case .askToJoin: return offers.offer(for: .knock)
        case .caption: return .caption(FormsCopy.needsInvitation)
        }
    }

    /// An action link asks over its preview and leaves the preview open if the person cancels.
    private func askToJoinLinked(
        _ summary: RoomPreviewSummary, offer: RoomPreviewOffer, page: RoomPreviewPageController, on window: NSWindow, in session: AccountSession
    ) {
        let name = UserText(RoomPreviewText.name(of: summary))
        let card = Self.cardLine(of: summary)
        switch offer {
        case .join:
            statistics.joinLinkSheets += 1
            let question = Confirmation(
                message: L10n.joinLinkTitle(room: name), detail: joinDetail(lines: [card].compactMap(\.self), of: session, asking: false),
                confirmTitle: L10n.joinLinkJoin())
            session.ui.confirm(question, on: window) { [weak self, weak page] answer in
                guard case .confirmed = answer, let page, self?.roomPreviewPage === page,
                      case .showing(let preview) = page.model.state else { return }
                page.join?(preview)
            }
        case .askToJoin:
            statistics.joinLinkSheets += 1
            let question = Confirmation(
                message: L10n.knockLinkTitle(room: name),
                detail: joinDetail(lines: [card].compactMap(\.self) + [L10n.knockLinkManagers()], of: session, asking: true),
                confirmTitle: L10n.joinLinkAskToJoin())
            session.ui.askForText(question, placeholder: L10n.joinLinkMessagePlaceholder(), initial: "", on: window) { [weak self, weak page] answer in
                guard case .confirmed(let message) = answer, let page, self?.roomPreviewPage === page,
                      case .showing(let preview) = page.model.state else { return }
                page.askToJoin?(preview, message)
            }
        case .caption, .nothing:
            break
        }
    }

    /// The room card's line of a link's question: the address and the member count when known.
    private static func cardLine(of summary: RoomPreviewSummary) -> String? {
        let count = summary.joinedMembers > 0 ? Int(clamping: summary.joinedMembers) : nil
        return switch (summary.alias?.rawValue, count) {
        case (let address?, let count?): L10n.joinLinkAddressAndCount(address: address, count: count)
        case (let address?, nil): L10n.joinLinkAddress(address: address)
        case (nil, let count?): L10n.joinLinkCount(count: count)
        case (nil, nil): nil
        }
    }

    /// The sentences under a join question: `lines`, then, with more than one account signed in on this Mac, the account
    /// the join or request goes from.
    func joinDetail(lines: [String], of session: AccountSession, asking: Bool = false) -> String {
        guard signedInAccounts.count > 1 else {
            return lines.joined(separator: "\n")
        }
        let user = session.surface.account.userId.rawValue
        return (lines + [asking ? L10n.knockLinkAskingAs(user: user) : L10n.joinLinkJoiningAs(user: user)]).joined(separator: "\n")
    }

    /// Joins the previewed `room` through `via` and shows it once the store records the join; a refusal is said, worded
    /// for the account's access.
    func joinPreviewed(_ room: RoomId, via: [ServerName], guests: Bool, in session: AccountSession) {
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let server = session.surface.account.userId.server.rawValue
        let known: KnownGuestAccess = guests ? .canJoin : .otherOrUnknown
        session.ui.spawn { [weak self] ui in
            switch await links.join(room, via: via, access: access, known: known) {
            case .joined:
                self?.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
            case .refused(let refusal):
                ui.inform(GuestCopy.joinRefusal(refusal, server: server), on: self?.window)
            case .notRecorded:
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            case .stoppedWaiting:
                break
            }
        }
    }

    /// Waits for the explicit join to reach the account store before opening the conversation.
    private func joinFromPreview(_ preview: UnjoinedRoomPreview, page: RoomPreviewPageController, via: [ServerName], in session: AccountSession) {
        guard roomPreviewPage === page, !page.actionInProgress,
              case .showing(let current) = page.model.state, current.summary == preview.summary, page.offer(for: current) == .join,
              session.capabilities.availability(of: .joinRoom) == .offered else { return }
        page.beginMembershipAction()
        // The footer says Joining… while the server has not answered, and a refusal under the Join (DESIGN.md 3.21.1-2).
        page.show(.joining)
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let server = session.surface.account.userId.server.rawValue
        let room = preview.summary.id
        let known: KnownGuestAccess = preview.summary.guestsCanJoin ? .canJoin : .otherOrUnknown
        session.ui.spawn { [weak self, weak page] _ in
            let answer = await links.join(room, via: via, access: access, known: known)
            guard let self, let page, self.roomPreviewPage === page else { return }
            switch answer {
            case .joined:
                // Keep the action held while the preview covers the first local read.
                self.showJoinedPreview(room, of: account)
            case .refused(let refusal):
                page.actionInProgress = false
                page.show(.refused(refusal, server: server))
            case .notRecorded:
                page.actionInProgress = false
                page.show(.none)
                page.actionNotice = RoomAdminCopy.failure(.storage)
            case .stoppedWaiting:
                page.actionInProgress = false
                page.show(.none)
            }
        }
    }

    /// Sends the confirmed knock and leaves the preview in place with a pending status.
    private func knockFromPreview(
        _ preview: UnjoinedRoomPreview, page: RoomPreviewPageController, via: [ServerName], message: String, in session: AccountSession
    ) {
        guard roomPreviewPage === page, !page.actionInProgress, !page.requestSent,
              case .showing(let current) = page.model.state, current.summary == preview.summary, page.offer(for: current) == .askToJoin,
              session.capabilities.availability(of: .knock) == .offered else { return }
        page.beginMembershipAction()
        let actions = session.actions
        let surface = session.surface
        let account = surface.key
        let user = surface.account.userId
        let watch = JoinWatch(readers: surface.readers, feed: surface.feed, own: user, access: session.capabilities.current.tokenAccess)
        let known: KnownGuestAccess = preview.summary.guestsCanJoin ? .canJoin : .otherOrUnknown
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = preview.summary.id
        session.ui.spawn { [weak self, weak page] _ in
            let result: KnockWatchEnd
            do {
                let intent = try await actions.knock(room, via: via, reason: text.isEmpty ? .none : .stated(text))
                result = await watch.knockEnd(of: intent, in: room, known: known)
            } catch {
                Log.ui.error("a request to join could not be recorded: \(cases: error)")
                if let page, self?.roomPreviewPage === page {
                    page.actionInProgress = false
                    page.actionNotice = RoomAdminCopy.failure(.storage)
                }
                return
            }
            guard let self, let page, self.roomPreviewPage === page else { return }
            switch result {
            case .knocked: page.requestSent = true
            case .joined:
                self.showJoinedPreview(room, of: account)
                return
            case .refused(let refusal): page.actionNotice = GuestCopy.joinRefusal(refusal, server: user.server.rawValue)
            case .stoppedWaiting: break
            }
            page.actionInProgress = false
        }
    }

    /// Keeps the preview on the card while the joined conversation draws its first frame.
    private func showJoinedPreview(_ room: RoomId, of account: AccountKey) {
        coverRoomPreview(switchingTo: room)
        show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
    }
}
