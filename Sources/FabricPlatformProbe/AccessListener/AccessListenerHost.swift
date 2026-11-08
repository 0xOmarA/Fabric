internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricMCPTesting
internal import FabricPlatform
internal import Foundation
internal import os

/// The probe listener of agent access's platform legs (AA 18; PLAN W12.10): when the platform suite names it in the
/// results folder, the headless role checks in to `<bundle id>.mcp` with `XPCAccessListener`, measures every
/// connection as the agent will (3.5), closes a connection it could not measure, and serves the protocol-only handler
/// to the rest, recording each measurement. Its requirement names the helper's identifier and the probe's own team. W12.7e wires
/// the real server into the agent; until then these legs run here.
enum AccessListenerHost {
    /// The marker file the platform suite writes into the results folder.
    static let markerName = "access-listener"

    /// Serves when the marker is present; returns at once otherwise.
    static func runIfRequested(recorder: ProbeRecorder, bundleIdentifier: String) async {
        let marker = recorder.folder.appending(path: markerName)
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else {
            return
        }
        let service = XPCAccessListener.serviceName(bundleIdentifier: bundleIdentifier)
        let listener = XPCAccessListener(service: service, requirement: XPCAccessListener.helperRequirement(service: service))
        listener.start()
        recorder.record(.commandResult, token: "access-listener", values: ["service": service])
        Log.platform.notice("probe access listener checked in")
        let server = MCPServer(listener: listener, handler: ProtocolOnlyHandler()) { context in
            recorder.record(.commandResult, token: "access-connection", values: values(of: context.principal))
            return XPCAccessListener.admitMeasuredOnly(context.principal)
        }
        await server.run()
    }

    /// The recorded form of a measurement.
    private static func values(of measurement: PeerMeasurement) -> [String: String] {
        guard let client = measurement.principal as? ClientMeasurement else {
            return ["outcome": "foreign"]
        }
        switch client {
        case .unidentifiable(let failure):
            return ["outcome": "unidentifiable", "failure": String(describing: failure)]
        case .measured(let measured):
            return [
                "outcome": "measured", "code": String(decoding: measured.code.jsonValue().encoded(), as: UTF8.self),
                "kind": measured.kind.rawValue, "displayName": String(describing: measured.displayName),
                "pid": String(measured.process.pid), "steps": String(measured.steps),
                "warnings": measured.warnings.map(\.rawValue).sorted().joined(separator: ","),
            ]
        }
    }
}
