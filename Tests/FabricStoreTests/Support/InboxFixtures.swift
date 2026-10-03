import FabricCore
import FabricStore
import Foundation

/// Inbox commands for tests.
enum InboxFixtures {
    /// A command of `kind` at payload `version`, written by the app, in lane `lane`.
    static func command(kind: String, version: Int64, lane: InboxLane = .independent, origin: ProcessRole = .app)
        throws -> InboxCommand
    {
        InboxCommand(
            id: CommandID.random(), kind: InboxCommandKind(kind), payloadVersion: try PayloadVersion(version),
            lane: lane, envelope: Array("{\"origin\":\"ui\",\"kind\":\"\(kind)\"}".utf8), origin: origin,
            trace: TraceID.random())
    }
}
