import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricTestDoubles
import FabricTestHarness
import FabricUI
import Foundation
import Synchronization

/// The identity server's side of a capability test: an app launched with `IdentityServerStandIn` on its transport,
/// Server Settings' form, and the reads at tuwunel that check what the app wrote there.
extension CapabilityScenario {
    /// Launches the app as it ships with `IdentityServerStandIn` at `https://id.capability.test` on its transport,
    /// serving `policies`; the stand-in also serves `account`'s server name's `.well-known` naming itself when
    /// `suggested`, and asks tuwunel whose OpenID token each registration carries.
    ///
    /// tuwunel advertises `m.3pid_changes` enabled only when its email sender is configured, which the test servers'
    /// is not; with `threePidChanges` the app's listener rewrites that one capability to enabled, standing for such a
    /// server, and every other fact of the answer stays tuwunel's.
    func launchAppWithIdentityServer(
        for account: TestAccount, policies: [StandInPolicy] = [], suggested: Bool = false, threePidChanges: Bool = true, supportPage: String? = nil
    ) async throws -> (app: CapabilityApp, identity: IdentityServerStandIn) {
        let tenant = server.tenant
        let made = StandInSlot()
        let app = try await launchApp { transport, listener in
            let standIn = IdentityServerStandIn(
                host: "id.capability.test", inner: transport, homeserver: listener.url, policies: policies,
                wellKnownHost: suggested || supportPage != nil ? account.userID.server.hostname : nil, supportPage: supportPage,
                verify: { token in
                    let path = "/_matrix/federation/v1/openid/userinfo"
                    guard let answer = try? await tenant.request(RawAdminRequest(method: .get, path: path, query: ["access_token": token]), as: nil),
                        answer.status == 200, let root = try? answer.document().root
                    else {
                        return nil
                    }
                    return try? root.decode(String.self, at: "sub")
                },
                direct: { method, path, body in
                    let verb: FabricTestHarness.HTTPMethod = method == "PUT" ? .put : .post
                    guard let answer = try? await tenant.request(RawAdminRequest(method: verb, path: path, body: body), as: account) else {
                        return (0, nil)
                    }
                    return (answer.status, try? answer.document().root.value())
                })
            made.standIn = standIn
            return standIn
        }
        guard let standIn = made.standIn else {
            throw CapabilityFailure.rested("the identity server stand-in", report: "the app's transport was not wrapped")
        }
        if threePidChanges {
            _ = try await app.listener.addRule(
                .exactPath("/_matrix/client/v3/capabilities"), .rewrite([.set(path: "capabilities/m.3pid_changes", value: ["enabled": true])]))
        }
        return (app, standIn)
    }

    /// `account`'s global account data of `type` as tuwunel serves it; nil when it has none.
    func accountData(_ type: String, of account: TestAccount) async throws -> JSONValue? {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_matrix/client/v3/user/\(user)/account_data/\(type)"
        let answer = try await server.tenant.request(RawAdminRequest(method: .get, path: path), as: account)
        guard answer.status == 200 else {
            return nil
        }
        return try answer.document().root.value()
    }

    /// Gives `account` the email address `address` on tuwunel through the operator's admin API (`PUT
    /// /_synapse/admin/v2/users/{userId}` with `threepids`, which tuwunel implements), as a server's administrator would.
    func giveEmail(_ address: String, to account: TestAccount) async throws {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_synapse/admin/v2/users/\(user)"
        _ = try await server.tenant.request(
            RawAdminRequest(method: .put, path: path, body: ["threepids": [["medium": "email", "address": .string(address)]]]),
            as: try server.tenant.operatorAccount())
            .requiring(status: 200..<300, path: path)
    }

    /// Locks `account` on tuwunel through the operator's admin API (`PUT /_matrix/client/v1/admin/lock/{userId}`), as the
    /// server's administrator would: every request of the account is refused with `M_USER_LOCKED` from then on.
    func lock(_ account: TestAccount) async throws {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_matrix/client/v1/admin/lock/\(user)"
        _ = try await server.tenant.request(RawAdminRequest(method: .put, path: path, body: ["locked": true]), as: try server.tenant.operatorAccount())
            .requiring(status: 200..<300, path: path)
    }

    /// `account`'s addresses as tuwunel lists them (`GET /account/3pid`).
    func listedAddresses(of account: TestAccount) async throws -> [String] {
        let path = "/_matrix/client/v3/account/3pid"
        let root = try await server.tenant.request(RawAdminRequest(method: .get, path: path), as: account).requiring(status: 200..<300, path: path)
            .document().root
        return try (root["threepids"]?.elements() ?? []).map { item throws(JSONDecodingError) in try item.decode(String.self, at: "address") }
    }

    /// Sets `account`'s global account data of `type` straight at tuwunel, as another client of the same person does.
    func setAccountData(_ type: String, to content: JSONValue, of account: TestAccount) async throws {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_matrix/client/v3/user/\(user)/account_data/\(type)"
        _ = try await server.tenant.request(RawAdminRequest(method: .put, path: path, body: content), as: account).requiring(status: 200..<300, path: path)
    }
}

extension CapabilityApp {
    /// The pages the window opened in the default browser (the offscreen presentation records them), oldest first.
    var openedInBrowser: [URL] {
        if case .offscreen(let recorder) = parts.presentation {
            return recorder.openedInBrowser
        }
        return []
    }

    /// Opens Settings › Accounts › Server Settings of the shown account and returns its form.
    func openServerSettings() async throws -> AccountFormModel {
        let window = try window
        let key = try session.surface.key
        let pane = SettingsPane.account(key, tab: .serverSettings)
        await act { window.openSettings(pane) }
        try await settle("Server Settings") {
            guard let panes = window.settings?.panes else {
                return false
            }
            _ = panes.content(for: pane)
            return panes.accountModels(key) != nil
        }
        guard let form = window.settings?.panes.accountModels(key)?.form else {
            throw CapabilityFailure.rested("Server Settings", report: "no account models")
        }
        return form
    }
}

extension CapabilityApp {
    /// Opens Add People from the shown conversation's details, waits until it takes email addresses (the composition
    /// reads the account's identity server first), types `entries` as a person types them, presses Add and waits until
    /// every entry has its result.
    func inviteByAddress(_ entries: [String]) async throws -> InviteSheetController {
        let window = try window
        await act { window.openConversationDetails() }
        try await settle("the details sheet") { window.details.sheet != nil }
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the details sheet")
        }
        await act { details.handle(.invitePeople) }
        try await settle("Add People taking email addresses") { window.shownForm(InviteSheetController.self)?.model.addresses != nil }
        guard let sheet = window.shownForm(InviteSheetController.self), let picker = sheet.picker else {
            throw CapabilityFailure.noForm("Add People's people field")
        }
        await act {
            picker.field.text = entries.joined(separator: ", ")
            sheet.add()
        }
        try await settle("every invite answered") {
            if case .finished = sheet.model.state { true } else { false }
        }
        return sheet
    }

    /// New Group or Room named `name`, its People step given `entries` as a person types them once the step takes email
    /// addresses: the room created and shown.
    func createRoomInvitingByAddress(named name: String, _ entries: [String]) async throws -> RoomId {
        let window = try window
        let session = try session
        await act { window.perform(.newRoom) }
        try await settle("New Group or Room's sheet") { window.shownForm(CreateRoomSheetController.self) != nil }
        guard let sheet = window.shownForm(CreateRoomSheetController.self) else {
            throw CapabilityFailure.noForm("New Group or Room")
        }
        let fields = sheet.view.descendants(of: FormTextBox.self)
        guard fields.count == 2 else {
            throw CapabilityFailure.noForm("step 1's name and topic fields")
        }
        await act {
            Self.type(name, into: fields[0])
            sheet.next()
        }
        await act { sheet.next() }
        try await settle("the People step taking email addresses") { sheet.model.offer.emailInvitees == .offered }
        guard sheet.stepShown == 3, let picker = sheet.picker else {
            throw CapabilityFailure.noForm("step 3's people field (step \(sheet.stepShown) is shown)")
        }
        await act {
            picker.field.text = entries.joined(separator: ", ")
            sheet.createPressed()
        }
        try await settle("the created room shown") {
            if case .created(let room) = sheet.model.state { session.shownRoom == room } else { false }
        }
        guard case .created(let room) = sheet.model.state else {
            throw CapabilityFailure.noForm("the created room (\(sheet.model.state))")
        }
        return room
    }

    /// The Members tab of the shown conversation's details, once its rows hold what `done` waits for.
    func membersTab(until done: @escaping ([DetailsMemberListRow]) -> Bool) async throws -> [DetailsMemberListRow] {
        let window = try window
        if window.details.sheet == nil {
            await act { window.openConversationDetails() }
        }
        try await settle("the details sheet") { window.details.sheet != nil }
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the details sheet")
        }
        await act { details.select(.members) }
        try await settle("the Members tab") { done(details.members.rows) }
        return details.members.rows
    }

    /// Does what a control of the shown conversation's details does.
    func handleDetails(_ command: DetailsCommand) async throws {
        let window = try window
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the details sheet")
        }
        await act { details.handle(command) }
    }
}

/// Holds the stand-in the launch's transport wrapper made.
private final class StandInSlot: Sendable {
    /// The stand-in, once made.
    private let made = Mutex<IdentityServerStandIn?>(nil)

    /// The stand-in, once made.
    var standIn: IdentityServerStandIn? {
        get { made.withLock { $0 } }
        set { made.withLock { $0 = newValue } }
    }
}
