import FabricCore
import FabricPlatform
import FabricStore
import Foundation
import Testing
import os

/// The child side of the two-process tests: each test runs only in a process that `PlatformChild.start` launched
/// for its scenario, and does nothing in an ordinary run.
@Suite(.serialized)
struct PlatformChildProcess {
    /// The signal echo: observes the parent's namespace, confirms its observers with the notification daemon, reports
    /// readiness, collects every signal up to the terminator, writes them down and answers with `agentStatusChanged`.
    @Test(.enabled(if: PlatformChildScenario.current == .signalEcho))
    func childEchoesTheSignalsItReceives() async throws {
        // Arrange
        let environment = try PlatformChildEnvironment.current()
        let signals = DistributedProcessSignals(namespace: environment.namespace)
        let incoming = signals.incoming()
        _ = try await SignalEcho.confirmObserving(incoming, namespace: environment.namespace)
        try environment.write("ready", to: SignalEcho.readyMarker)

        // Act
        var received: [ProcessSignal] = []
        for await signal in incoming {
            received.append(signal)
            if signal == SignalEcho.terminator {
                break
            }
        }
        try environment.write(SignalEcho.encode(received), to: SignalEcho.receivedMarker)
        signals.post(.agentStatusChanged)

        // Assert
        #expect(received.last == SignalEcho.terminator)
    }

    /// The log export child: logs its markers and secret-shaped strings under the parent's subsystem, exports its own
    /// process store and reports its pid. The export starts at the distant past: the store of this fresh process holds
    /// only its own entries, so no clock reading bounds it.
    @Test(.enabled(if: PlatformChildScenario.current == .logExport))
    func childLogsAndExportsItsOwnEntries() async throws {
        // Arrange
        let environment = try PlatformChildEnvironment.current()
        let start = Date.distantPast
        let logger = Logger(subsystem: environment.namespace, category: "platform")
        let pid = ProcessInfo.processInfo.processIdentifier
        for index in 0..<LogExportSamples.linesPerProcess {
            logger.notice("\(LogExportSamples.childMarker, privacy: .public) \(index, privacy: .public) \(LogExportSamples.secrets, privacy: .public)")
        }

        // Act
        let summary = try await OSLogExporter(subsystem: environment.namespace).export(
            .thisProcess, since: start, to: environment.folder.appending(path: LogExportSamples.childFile))
        try environment.write(String(pid), to: LogExportSamples.childDoneMarker)

        // Assert
        #expect(summary.entries == LogExportSamples.linesPerProcess)
    }
}
