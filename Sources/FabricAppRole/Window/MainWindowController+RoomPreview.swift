internal import AppKit
package import FabricCore
internal import FabricAccount
package import FabricAPI
package import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// The room preview (DESIGN.md 3.15.3, 3.15.8): a room the account has not joined, opened from Browse Public Rooms'
/// View or from a link to the room, shows as a sheet on the window over the account's `RoomPreviewModel`, with Join or
/// Ask to Join as the account and the room allow.
extension MainWindowController {
    /// Whether the account of `session` may preview rooms it is not in.
    func mayPreview(in session: AccountSession) -> Bool {
        session.capabilities.availability(of: .preview) == .offered
    }

    /// Shows the preview of `target` for `session`'s account, read through `via` when the account's server knows nothing
    /// of the room, in place of the form shown before. Join joins through `via` and shows the conversation; Ask to Join
    /// sends the request with its message.
    package func presentRoomPreview(_ target: RoomOrAlias, via: [ServerName], in session: AccountSession, intent: LinkIntent = .open) {
        let model = session.surface.makeRoomPreview()
        let offers = RoomPreviewOffers(
            mayJoin: session.capabilities.availability(of: .joinRoom) == .offered, mayKnock: session.capabilities.availability(of: .knock) == .offered)
        let page = RoomPreviewPageController(model: model, photos: session.avatars, offers: offers, placement: .window(CGSize(width: 640, height: 560)))
        page.close = { [weak self] in self?.closeForm() }
        page.join = { [weak self, weak session, weak page] preview in
            guard let self, let session else {
                return
            }
            self.joinPreviewed(preview.summary.id, via: via, guests: preview.summary.guestsCanJoin, in: session, from: page)
        }
        page.askToJoin = { [weak self, weak session] preview, message in
            guard let self, let session else {
                return
            }
            self.closeForm()
            self.askToJoinPreviewed(preview.summary.id, via: via, message: message, in: session)
        }
        present(.roomPreview(model), titled: L10n.roomPreviewTitle(), in: session.ui, controller: page)
        model.open(target, via: via)
        if intent == .join {
            askOnFirstAnswer(of: model, page: page, offers: offers, via: via, in: session)
        }
    }

    /// An `action=join` link's question (DESIGN 3.15.5): once the preview has its first answer, a sheet over it asks what
    /// its bar would answer: 'Join "…"?' where the bar offers Join, 'Ask to join "…"?' with a message field where it
    /// offers Ask to Join, nothing where it offers neither (needs an invitation, banned, already in it) or the preview
    /// failed. Nothing is sent unless the person confirms; Cancel leaves the preview with its bar. A preview closed or
    /// replaced meanwhile asks nothing.
    private func askOnFirstAnswer(
        of model: RoomPreviewModel, page: RoomPreviewPageController, offers: RoomPreviewOffers, via: [ServerName], in session: AccountSession
    ) {
        let state = withObservationTracking {
            model.state
        } onChange: { [weak self, weak model, weak page, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak model, weak page, weak session] in
                    guard let self, let model, let page, let session else {
                        return
                    }
                    self.askOnFirstAnswer(of: model, page: page, offers: offers, via: via, in: session)
                }
            }
        }
        switch state {
        case .idle, .loading, .failed:
            return
        case .showing(let preview):
            guard let form, case .roomPreview(let shown) = form.kind, shown === model else {
                return
            }
            askToJoinLinked(preview, offer: offers.offer(for: preview.action), via: via, on: form.window, page: page, in: session)
        }
    }

    /// The question of an `action=join` link over its preview's sheet `sheet`, for the bar's `offer`.
    private func askToJoinLinked(
        _ preview: UnjoinedRoomPreview, offer: RoomPreviewOffer, via: [ServerName], on sheet: NSWindow, page: RoomPreviewPageController,
        in session: AccountSession
    ) {
        let summary = preview.summary
        let name = UserText(RoomPreviewText.name(of: summary))
        let card = Self.cardLine(of: summary)
        switch offer {
        case .join:
            statistics.joinLinkSheets += 1
            let question = Confirmation(
                message: L10n.joinLinkTitle(room: name), detail: joinDetail(lines: [card].compactMap(\.self), of: session, asking: false),
                confirmTitle: L10n.joinLinkJoin())
            session.ui.confirm(question, on: sheet) { [weak self, weak session, weak page] answer in
                guard case .confirmed = answer, let self, let session else {
                    return
                }
                self.joinPreviewed(summary.id, via: via, guests: summary.guestsCanJoin, in: session, from: page)
            }
        case .askToJoin:
            statistics.joinLinkSheets += 1
            let question = Confirmation(
                message: L10n.knockLinkTitle(room: name),
                detail: joinDetail(lines: [card].compactMap(\.self) + [L10n.knockLinkManagers()], of: session, asking: true),
                confirmTitle: L10n.joinLinkAskToJoin())
            session.ui.askForText(question, placeholder: L10n.joinLinkMessagePlaceholder(), initial: "", on: sheet) { [weak self, weak session] answer in
                guard case .confirmed(let message) = answer, let self, let session else {
                    return
                }
                self.closeForm()
                self.askToJoinPreviewed(summary.id, via: via, message: message, in: session)
            }
        case .caption, .nothing:
            return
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

    /// Joins the previewed `room` through `via` and shows it once the store records the join. While the preview `page`
    /// is still shown it stays, saying Joining… and then any refusal under its Join (DESIGN.md 3.21.1–2); a refusal of
    /// a preview already closed is said on the window, worded for the account's access.
    func joinPreviewed(_ room: RoomId, via: [ServerName], guests: Bool, in session: AccountSession, from page: RoomPreviewPageController? = nil) {
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let known: KnownGuestAccess = guests ? .canJoin : .otherOrUnknown
        page?.show(.joining)
        session.ui.spawn { [weak self, weak page] ui in
            let outcome = await links.join(room, via: via, access: access, known: known)
            guard let self else {
                return
            }
            let shownPage = page.flatMap { self.isShowingForm($0) ? $0 : nil }
            switch outcome {
            case .joined:
                if shownPage != nil {
                    self.closeForm()
                }
                self.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
            case .refused(let refusal):
                if let shownPage {
                    shownPage.show(.refused(refusal))
                } else {
                    ui.inform(GuestCopy.joinRefusal(refusal), on: self.window)
                }
            case .notRecorded:
                if let shownPage {
                    shownPage.show(.refused(RoomAdminCopy.failure(.storage), retry: true))
                } else {
                    ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
                }
            case .stoppedWaiting:
                page?.show(.none)
            }
        }
    }

    /// Whether `page` is the form the window shows now.
    private func isShowingForm(_ page: NSViewController) -> Bool {
        form?.window.contentViewController === page
    }

    /// Asks to join the previewed `room` through `via` with `message` as the request's reason (none when blank).
    private func askToJoinPreviewed(_ room: RoomId, via: [ServerName], message: String, in session: AccountSession) {
        let actions = session.actions
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        session.ui.spawn { [weak self] ui in
            do {
                try await actions.knock(room, via: via, reason: text.isEmpty ? .none : .stated(text))
            } catch {
                Log.ui.error("a request to join could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }
}
