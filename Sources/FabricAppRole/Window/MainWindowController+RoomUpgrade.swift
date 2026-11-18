internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricProtocol
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Room Settings' Upgrade card (`POST /rooms/{roomId}/upgrade`, `room_upgrades.md`): the conversation's room version, a
/// plain sentence of what an upgrade does, and Upgrade Conversation… where the room's plan allows it now (the server
/// offers a newer default version and the account may send the tombstone, `RoomUpgradePlan.command(to:creators:)`).
/// The question says what happens and that it cannot be undone; once the server made the new room, the window follows
/// it there. The Settings tab keeps the card's handler (`RoomAdminActions`); the handler holds the session weakly, as the
/// other admin cards' handlers do, so the tab never keeps the session.
extension MainWindowController {
    /// The Upgrade card of `room`, or nil where the room's version or the server's versions are not known.
    func upgradeCard(of room: RoomId, plan reading: RoomUpgradePlanReading, actions: RoomAdminActions, session: AccountSession) -> NSView? {
        guard case .plan(let plan) = reading else {
            return nil
        }
        let target = plan.proposedTarget
        let offered = target != plan.advice.current && (try? plan.command(to: .serverDefault, creators: .carried)) != nil
        var rows: [SettingsRow] = [
            .label(
                label: L10n.roomUpgradeVersion(), value: L10n.roomUpgradeVersionValue(version: plan.advice.current.rawValue), placeholder: false,
                line: offered ? L10n.roomUpgradeLine(version: target.rawValue) : nil, glyph: nil, link: nil, monospaced: false)
        ]
        var handlers: [@MainActor () -> Void] = []
        if offered {
            rows.append(.action(symbol: .arrowUpCircle, title: L10n.roomUpgradeAction(), action: #selector(RoomAdminActions.fire(_:))))
            handlers.append { [weak self, weak session] in
                guard let self, let session else {
                    return
                }
                self.confirmUpgrade(plan, to: target, in: room, session: session)
            }
        }
        return adminCard(L10n.roomUpgradeTitle(), rows: rows, handlers: handlers, actions: actions)
    }

    /// Asks before upgrading, then upgrades and opens the new room.
    private func confirmUpgrade(_ plan: RoomUpgradePlan, to target: RoomVersion, in room: RoomId, session: AccountSession) {
        let question = Confirmation(
            message: L10n.roomUpgradeQuestion(), detail: L10n.roomUpgradeDetail(version: target.rawValue), confirmTitle: L10n.roomUpgradeConfirm(),
            destructive: true)
        let upgrader = session.surface.admin.upgrader
        ask(about: room, of: session.surface.key, details: true) { session.ui.confirm(question, on: detailsQuestionWindow, answer: $0) } answer: {
            [weak self, weak session] answer in
            guard case .confirmed = answer, let self, let session else {
                return
            }
            session.ui.spawn { [weak self, weak session] ui in
                let outcome = await upgrader.upgrade(plan, to: .serverDefault, creators: .carried)
                guard let self, let session, self.session === session else {
                    return
                }
                switch outcome {
                case .upgraded(let successor):
                    self.closeDetails()
                    session.open(successor, origin: .keyboard)
                case .refused:
                    ui.inform(L10n.roomAdminRefused(), on: self.detailsQuestionWindow)
                case .failed(let failure):
                    ui.inform(RoomAdminCopy.failure(failure), on: self.detailsQuestionWindow)
                }
            }
        }
    }
}
