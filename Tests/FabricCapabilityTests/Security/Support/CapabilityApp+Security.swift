import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricUI
import Foundation

/// The security surfaces of the app as it ships, driven as the user drives them (PLAN W15.2): Settings › Privacy &
/// Security's encryption card (its overview and its actions), the verification sheet the window opens for a flow,
/// Settings › Accounts › Devices, and the failure line of a held message. Each reads or presses what the window's views
/// read and press; none builds a part of the composition.
extension CapabilityApp {
    /// This device of the signed-in account.
    var device: DeviceId {
        get throws {
            try session.surface.account.deviceId
        }
    }

    // MARK: Privacy & Security

    /// The encryption card's overview as its rows read it (`SecurityModel.content`), nil until its first read.
    func securityOverview() throws -> SecurityOverview? {
        switch try session.settings.security.content {
        case .loaded(let overview), .failedKeeping(let overview, _): overview
        case .loading, .failed: nil
        }
    }

    /// The This Mac row's identity state, nil until the card first read it.
    func ownIdentity() throws -> OwnIdentityState? {
        try securityOverview()?.identity
    }

    /// Settles until This Mac reads `wanted` on the encryption card.
    func settle(identity what: String, _ wanted: @escaping (OwnIdentityState) -> Bool) async throws {
        try await settle(what) { (try? self.ownIdentity()).flatMap { $0.map(wanted) } ?? false }
    }

    /// Clicks the encryption card's control for `action` (`SecurityActionModel.begin`), confirms its question when it
    /// asks one, and settles until the action ended; how it ended.
    @discardableResult
    func perform(_ action: SecurityAction) async throws -> SecurityResult {
        let actions = try session.settings.securityActions
        await act { actions.begin(action) }
        if case .confirming = actions.state {
            await act { actions.confirm() }
        }
        try await settle("the security action \(action) ending") {
            if case .finished = actions.state { true } else { false }
        }
        guard case .finished(_, let result) = actions.state else {
            throw CapabilitySecurityFailure.actionDidNotEnd("\(actions.state)")
        }
        await act { actions.dismiss() }
        return result
    }

    // MARK: Verification sheet

    /// The verification sheet the window shows, if any.
    var verificationSheet: VerificationSheetModel? {
        get throws {
            try window.verificationSheet.model
        }
    }

    /// Settles until the window shows a verification sheet whose screen `wanted` accepts; that sheet.
    @discardableResult
    func settle(sheet what: String, _ wanted: @escaping (VerificationStep) -> Bool) async throws -> VerificationSheetModel {
        try await settle(what) { ((try? self.verificationSheet)??.state.step).map(wanted) ?? false }
        guard let sheet = try verificationSheet else {
            throw CapabilitySecurityFailure.noVerificationSheet
        }
        return sheet
    }

    /// Presses the sheet's button for `action`.
    func press(_ action: VerificationAction, on sheet: VerificationSheetModel) async {
        await act { sheet.perform(action) }
    }

    // MARK: Devices

    /// Settings › Accounts › Devices, its list loaded.
    func devicesPane() async throws -> SessionsModel {
        let sessions = try session.settings.sessions
        try await settle("the devices list") {
            if case .listed = sessions.state.listing { true } else { false }
        }
        return sessions
    }

    /// The devices the Devices card lists, in its order.
    func listedDevices(_ pane: SessionsModel) -> [DeviceSession] {
        guard case .listed(let devices) = pane.state.listing else {
            return []
        }
        return devices
    }

    /// Whether the signed-in account's store lists `device` of `user` as the last key query it applied answered it:
    /// the device a share made from now on considers (EI 1.14). A precondition a test settles on, never an effect it
    /// asserts.
    func lists(_ device: DeviceId, of user: UserId) async -> Bool {
        guard let key = try? session.surface.account.key, let coordinator = composition.process?.runtime.coordinator,
            let runtime = await coordinator.runtime(of: key)
        else {
            return false
        }
        let listed = try? await runtime.readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(user), case .found(let stored) = try DeviceStore.device(device, of: nid, in: snapshot)
            else {
                return false
            }
            return stored.listing == .listed
        }
        return listed?.value ?? false
    }

    /// The authentication sheet every Settings pane asks through, answering a password stage with `password` once it
    /// asks.
    func answerPasswordStage(with password: String) async throws {
        let stages = try session.settings.stages
        try await settle("the password stage asked") {
            if case .asking = stages.state { true } else { false }
        }
        await act { stages.submitPassword(password) }
    }

    // MARK: Held messages

    /// The own messages on their way the shown timeline draws (echo rows), in order.
    func shownEchoes() throws -> [OutgoingEchoItem] {
        try window.timeline.displayed.compactMap { item in
            guard case .outgoing(let echo) = item.content else {
                return nil
            }
            return echo
        }
    }

    /// Chooses `action` on the echo row of `transaction`, as its failure line's button does (the timeline's row handler).
    func choose(_ action: TimelineRowAction, onEcho transaction: TransactionId) async throws {
        let timeline = try window.timeline
        guard let item = timeline.displayed.first(where: { item in
            if case .outgoing(let echo) = item.content { echo.transaction == transaction } else { false }
        }) else {
            throw CapabilitySecurityFailure.noEchoRow
        }
        await act { timeline.perform(action, on: item) }
    }

    /// The rows the shown timeline draws for encrypted events it could not read (yet), by event.
    func shownUndecryptable() throws -> [EventId] {
        try window.timeline.displayed.compactMap { item in
            switch item.content {
            case .undecryptable(let header, _), .awaitingDecryption(let header): header.event
            default: nil
            }
        }
    }
}

/// Why a security surface could not be driven to the state the test asked for.
enum CapabilitySecurityFailure: Error, CustomStringConvertible {
    /// The security action did not reach `finished`; the state it stayed in.
    case actionDidNotEnd(String)
    /// No verification sheet is shown.
    case noVerificationSheet
    /// The timeline draws no echo row for the transaction.
    case noEchoRow

    /// What went wrong.
    var description: String {
        switch self {
        case .actionDidNotEnd(let state): "the security action stayed \(state)"
        case .noVerificationSheet: "the window shows no verification sheet"
        case .noEchoRow: "the timeline draws no echo row for the message"
        }
    }
}
