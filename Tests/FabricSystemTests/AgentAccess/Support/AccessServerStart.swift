import FabricJSON
import FabricTestHarness

/// How an agent host's access server started (agent access 2.6, 17.3): listening on the port the system picked, or off
/// with the reason the host wrote. The host keeps running either way, so a wait for `accessListening` alone would never
/// end on a failure.
enum AccessServerStart: Equatable {
    /// `accessListening` on this port.
    case listening(port: UInt16)
    /// `accessFailed` with this reason.
    case failed(reason: String)

    /// The first of `accessListening` and `accessFailed` that `host` writes; the other wait is cancelled.
    static func of(_ host: ProcessRigHost) async throws -> AccessServerStart {
        try await withThrowingTaskGroup(of: AccessServerStart.self) { group in
            group.addTask {
                let event = try await host.next(event: "accessListening") { _ in true }
                guard let port = UInt16(exactly: try event.data.decode(Int64.self, at: "port")) else {
                    throw AccessServerStartFailure.failed("accessListening named no TCP port")
                }
                return .listening(port: port)
            }
            group.addTask {
                let event = try await host.next(event: "accessFailed") { _ in true }
                return .failed(reason: (try? event.data.decode(String.self, at: "reason")) ?? "")
            }
            guard let first = try await group.next() else {
                throw AccessServerStartFailure.noOutcome
            }
            group.cancelAll()
            return first
        }
    }

    /// The listening port, or a failure naming the host's reason.
    var port: UInt16 {
        get throws {
            switch self {
            case .listening(let port): return port
            case .failed(let reason): throw AccessServerStartFailure.failed(reason)
            }
        }
    }
}

/// Why a test could not reach the access server.
enum AccessServerStartFailure: Error, Equatable {
    /// Neither event arrived (the group ended empty).
    case noOutcome
    /// The host wrote `accessFailed`.
    case failed(String)
}
