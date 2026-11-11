import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricUI
import Foundation

/// The user's side of agent access in the app (agent access 4.4, 4.5; DESIGN.md 3.24.13), driven through the window
/// as Alice would: the request's notice opens Settings › Agents on the request, Review… opens its approval sheet, and
/// Allow writes the grant through the app's own writer.
extension CapabilityApp {
    /// Opens Settings › Agents on the request `code`, as its notice opens it, and settles until the pane lists it.
    func agentsPane(onRequest code: String) async throws -> AgentsPaneModel {
        let window = try window
        await act { window.openSettings(.agents(request: RequestCode(code))) }
        try await settle("Settings open on Agents") { window.settings != nil }
        guard let settings = window.settings else {
            throw CapabilityFailure.noSettings
        }
        let agents = settings.panes.agents
        try await settle("the request listed in Settings › Agents") { agents.facts.apps.rows.contains { $0.request == code } }
        return agents
    }

    /// Opens Settings › Agents as the person does from the menu, with no request named (agent access 4.4 step 7: no
    /// notice, as without notification permission or once the notice is gone), and settles until the pane lists the
    /// request `code` as waiting.
    func agentsPaneWithoutNotice(listing code: String) async throws -> AgentsPaneModel {
        let window = try window
        await act { window.openSettings(.agents(request: nil)) }
        try await settle("Settings open on Agents") { window.settings != nil }
        guard let settings = window.settings else {
            throw CapabilityFailure.noSettings
        }
        let agents = settings.panes.agents
        try await settle("the request listed in Settings › Agents") { agents.facts.apps.rows.contains { $0.request == code } }
        return agents
    }

    /// Approves `client` as its user would (agent access 4.4): its first call is refused with its request's code,
    /// Settings › Agents opens on the request, Review… shows the approval sheet, and Allow keeps Read Only, or Read and
    /// Send when `readAndSend`, with "I understand" checked and the rest as the sheet starts; returns once the pane shows
    /// the app approved and the agent read the grant.
    func approve(_ client: CapabilityMCPClient, readAndSend: Bool) async throws {
        let refused = try await client.call("list_accounts")
        guard refused.errorCode == "client_not_approved", let code = try? refused.error?.decode(String.self, at: "request_code") else {
            throw CapabilityFailure.refused("a new client's first call was not refused for approval: \(refused.text)")
        }
        let agents = try await agentsPane(onRequest: code)
        await act { agents.perform(.review(code)) }
        try await settle("the approval sheet") { agents.facts.approval?.code == code }
        guard let sheet = agents.facts.approval else {
            throw CapabilityFailure.noSettings
        }
        var choice = sheet.initialChoice
        choice.readAndSend = readAndSend
        choice.understood = true
        await act { agents.perform(.allow(code, choice)) }
        let status = readAndSend ? AgentsCopy.canReadAndSend : AgentsCopy.canRead
        try await settle("the approval kept") {
            agents.facts.approval == nil && agents.facts.apps.rows.contains { $0.name == client.identity && $0.status == status }
        }
    }
}

extension AgentAppsState {
    /// The rows listed, none while the apps are being read or cannot be read.
    var rows: [AgentAppRow] {
        guard case .listed(let rows) = self else {
            return []
        }
        return rows
    }
}

extension CapabilityServer {
    /// The `formatted_body` of `event` in `room` as `reader` reads the event at tuwunel, `nil` when it has none.
    func formattedBody(of event: EventId, in room: RoomId, as reader: TestAccount) async throws -> String? {
        let segment = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text }
        let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/event/\(segment(event.rawValue))"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        return try? response.document().root.member("content").decode(String.self, at: "formatted_body")
    }
}

extension CapabilityCounterpart {
    /// Syncs once and returns every membership nio has received for `user` in `room`, oldest first.
    func memberships(of user: UserId, in room: RoomId) async throws -> [String] {
        try await nio.syncOnce()
        return nio.peer.events(named: "room_event").compactMap { event in
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue, (try? data.decode(String.self, at: "type")) == "m.room.member",
                (try? data.member("source").decode(String.self, at: "state_key")) == user.rawValue
            else {
                return nil
            }
            return try? data.member("source").member("content").decode(String.self, at: "membership")
        }
    }
}

