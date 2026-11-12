import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricTestHarness
import FabricUI
import Foundation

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
        for account: TestAccount, policies: [StandInPolicy] = [], suggested: Bool = false, threePidChanges: Bool = true
    ) async throws -> (app: CapabilityApp, identity: IdentityServerStandIn) {
        let tenant = server.tenant
        let made = StandInSlot()
        let app = try await launchApp { transport, listener in
            let standIn = IdentityServerStandIn(
                host: "id.capability.test", inner: transport, homeserver: listener.url, policies: policies,
                wellKnownHost: suggested ? account.userID.server.hostname : nil,
                verify: { token in
                    let path = "/_matrix/federation/v1/openid/userinfo"
                    guard let answer = try? await tenant.request(RawAdminRequest(method: .get, path: path, query: ["access_token": token]), as: nil),
                        answer.status == 200, let root = try? answer.document().root
                    else {
                        return nil
                    }
                    return try? root.decode(String.self, at: "sub")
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
        return try JSONValue(json: answer.document().root)
    }

    /// Sets `account`'s global account data of `type` straight at tuwunel, as another client of the same person does.
    func setAccountData(_ type: String, to content: JSONValue, of account: TestAccount) async throws {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_matrix/client/v3/user/\(user)/account_data/\(type)"
        _ = try await server.tenant.request(RawAdminRequest(method: .put, path: path, body: content), as: account).requiring(status: 200..<300, path: path)
    }
}

extension CapabilityApp {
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
            _ = panes.view(for: pane)
            return panes.accountModels(key) != nil
        }
        guard let form = window.settings?.panes.accountModels(key)?.form else {
            throw CapabilityFailure.rested("Server Settings", report: "no account models")
        }
        return form
    }
}

/// Holds the stand-in the launch's transport wrapper made.
private final class StandInSlot: @unchecked Sendable {
    /// The stand-in, once made.
    var standIn: IdentityServerStandIn?
}
