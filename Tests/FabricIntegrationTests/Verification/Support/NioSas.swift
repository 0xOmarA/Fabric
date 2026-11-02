import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness

/// nio's own legacy to-device SAS (N1), driven through the EI peer's `ext_ei_nio_*` commands; with `duplicate`
/// every message nio sends goes out twice, so Fabric sees each event duplicated.
extension VerifyDriver {
    /// Queries `user`'s devices into nio's store.
    func nioTrack(_ user: UserId) async throws {
        _ = try await nio.peer.send("ext_ei_nio_track", ["user": .string(user.rawValue)])
    }

    /// nio starts a request-less SAS with `device` of `user`; the flow's transaction ID.
    func nioSasStart(_ user: UserId, device: DeviceId, duplicate: Bool) async throws -> String {
        try await nio.peer.send(
            "ext_ei_nio_sas_start", ["user": .string(user.rawValue), "device": .string(device.rawValue), "duplicate": .bool(duplicate)]
        ).decode(String.self, at: "txn")
    }

    /// nio syncs once with no long poll (what it reacts to is on the server already: Fabric settled its sends before)
    /// and sends what it queued; the types it sent.
    @discardableResult
    func nioSasSync(duplicate: Bool) async throws -> [String] {
        try await nio.peer.send("ext_ei_nio_sas_sync", ["duplicate": .bool(duplicate), "timeout_s": 0]).decode([String].self, at: "sent")
    }

    /// nio accepts the start of flow `txn`.
    func nioSasAccept(_ txn: String, duplicate: Bool) async throws {
        _ = try await nio.peer.send("ext_ei_nio_sas_accept", ["txn": .string(txn), "duplicate": .bool(duplicate)])
    }

    /// nio's codes for flow `txn`.
    func nioSasCodes(_ txn: String) async throws -> DriverCodes {
        let result = try await nio.peer.send("ext_ei_nio_sas_codes", ["txn": .string(txn)])
        return DriverCodes(emoji: try result.decode([Int64].self, at: "emoji").map(Int.init), decimals: try result.decode([Int64].self, at: "decimals").map(Int.init))
    }

    /// nio confirms the codes of flow `txn` and sends its MAC.
    func nioSasConfirm(_ txn: String, duplicate: Bool) async throws {
        _ = try await nio.peer.send("ext_ei_nio_sas_confirm", ["txn": .string(txn), "duplicate": .bool(duplicate)])
    }

    /// Whether nio verified the peer device in flow `txn`.
    func nioSasState(_ txn: String) async throws -> NioSasState {
        let result = try await nio.peer.send("ext_ei_nio_sas_state", ["txn": .string(txn)])
        guard try result.decode(Bool.self, at: "known") else {
            return NioSasState(verified: false, canceled: false, deviceVerified: false)
        }
        return NioSasState(
            verified: try result.decode(Bool.self, at: "verified"), canceled: try result.decode(Bool.self, at: "canceled"),
            deviceVerified: try result.decode(Bool.self, at: "device_verified"))
    }
}

/// nio's view of a SAS flow.
struct NioSasState: Sendable, Equatable {
    /// nio's SAS checked the peer's MAC.
    let verified: Bool
    /// nio's SAS was cancelled.
    let canceled: Bool
    /// nio marked the peer device verified.
    let deviceVerified: Bool
}
