import FabricCore
@testable import FabricPlatform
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

    @Test(.enabled(if: PlatformChildScenario.current == .updateReader))
    func childParticipatesInTheUpdateGate() async throws {
        let environment = try PlatformChildEnvironment.current()
        let installation = try updateInstallation(environment, mayCoordinate: false)
        let changes = try UpdateGateChanges(installation.control)
        var events = changes.events.makeAsyncIterator()
        let stamp = environment.namespace
        let disposition = try installation.roleAdmission(stamp: stamp)
        switch disposition {
        case .running(let lease):
            try environment.write("running", to: "ready")
            while try installation.journal()?.phase != .draining { _ = await events.next() }
            withExtendedLifetime(lease) {}
        case .parked:
            try environment.write("parked", to: "ready")
            while true {
                switch try installation.roleAdmission(stamp: stamp) {
                case .replaced:
                    try environment.write("replaced", to: "exited")
                    return
                case .running:
                    Issue.record("A parked old build reentered during replacement")
                    return
                case .parked:
                    guard await events.next() != nil else { return }
                }
            }
        case .replaced:
            Issue.record("Expected an active or parked launch")
        }
    }

    @Test(.enabled(if: PlatformChildScenario.current == .updateExchangeInterruption))
    func childExchangesThenLeavesPreparedJournalBehind() throws {
        let environment = try PlatformChildEnvironment.current()
        let installation = try updateInstallation(environment)
        let coordinator = try installation.coordinate()
        let gate = try installation.exclusive()
        let saved = try installation.journal()
        let journal = try #require(saved)
        try #require(coordinator != nil && gate != nil)
        try installation.exchange(journal, forward: true)
        try environment.write("yes", to: "swapped")
        withExtendedLifetime((coordinator, gate)) {}
    }

    private func updateInstallation(_ environment: PlatformChildEnvironment, mayCoordinate: Bool = true) throws -> UpdateInstallation {
        let path = try String(contentsOf: environment.folder.appending(path: "install-path"), encoding: .utf8)
        let parent = URL(filePath: path)
        return try UpdateInstallation(target: parent.appending(path: "Fabric.app"), allowedParent: parent, mayCoordinate: mayCoordinate)
    }

}
