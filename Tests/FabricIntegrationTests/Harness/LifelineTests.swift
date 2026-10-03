import Darwin
import Foundation
import Testing

import FabricTestHarness

/// Acceptance test of the lifelines: whatever happens to a test process, the harness's children go with it.
struct LifelineTests {
    /// A child test process starts a server, a nio peer and a proxy, reports the pids of all five processes (the lifeline shell, tuwunel, the shell's `cat`, the peer, the proxy), and kills itself with
    /// `SIGKILL`; the parent then waits for every one of those processes to disappear.
    @Test func crashedTestLeavesNoServerOrPeer() async throws {
        // Arrange
        let expectedExit = ExitTest.Condition.signal(SIGKILL)

        // Act
        let result = await #expect(processExitsWith: expectedExit, observing: [\.standardOutputContent]) {
            let instance = try await TuwunelInstance.start(InstanceVariant(suite: "lifeline", serverName: "crash.test"))
            let account = try await instance.registerUser(prefix: "crash")
            let nio = try await NioPeer.start(account: account, homeserver: instance.baseURL)
            let proxy = try await FaultProxy.start(upstream: instance.baseURL)
            let pids =
                [instance.process.processIdentifier] + instance.process.childProcessIdentifiers()
                + [nio.peer.process.processIdentifier, proxy.peer.process.processIdentifier]
            guard pids.count >= 5, pids.allSatisfy({ ProcessStatus.of($0) == .running }) else {
                throw HarnessFailure.timedOut(what: "all five processes running before the crash: \(pids)")
            }
            let line = "PIDS " + pids.map(String.init).joined(separator: " ") + "\n"
            FileHandle.standardOutput.write(Data(line.utf8))
            kill(getpid(), SIGKILL)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let pids = output.split(separator: "\n")
            .first { $0.hasPrefix("PIDS ") }
            .map { $0.dropFirst(5).split(separator: " ").compactMap { Int32($0) } }
        try await eventually("every child of the crashed test to be gone", timeout: .seconds(20)) {
            (pids ?? []).allSatisfy { ProcessStatus.of($0) == .gone }
        }

        // Assert
        #expect((pids?.count ?? 0) >= 5)
        #expect((pids ?? []).allSatisfy { ProcessStatus.of($0) == .gone })
    }
}
