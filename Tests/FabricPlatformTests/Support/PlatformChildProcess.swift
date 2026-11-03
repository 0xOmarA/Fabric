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
}
