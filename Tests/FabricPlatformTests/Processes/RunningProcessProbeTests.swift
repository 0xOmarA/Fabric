import AppKit
import FabricPlatform
import FabricRuntime
import Foundation
import Testing

/// Holder confirmation before escalation (backbone 3.3, PN 1.3.3, F-PN27): only this bundle's executable with policy
/// `.prohibited` is the headless role, the same executable with a UI policy is a UI role, anything else is
/// unconfirmed and a pid that is gone is not running; `terminate` sends `SIGTERM`.
struct RunningProcessProbeTests {
    /// The classification table of executable and activation policy.
    @Test func classificationRequiresThisExecutableAndItsPolicy() {
        // Arrange
        let fabric = URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric")
        let other = URL(filePath: "/Applications/Other.app/Contents/MacOS/Other")
        let cases: [(URL?, NSApplication.ActivationPolicy)] = [(fabric, .prohibited), (fabric, .regular), (fabric, .accessory), (other, .prohibited), (nil, .prohibited)]

        // Act
        let classified = cases.map { ProcessClassification.classify(executable: $0.0, policy: $0.1, expected: fabric) }

        // Assert
        #expect(classified == [.headlessRole, .uiRole, .uiRole, .unconfirmed, .unconfirmed])
    }

    /// A live process that is no application of this bundle is unconfirmed, and after it exits it is not running.
    @Test func liveForeignProcessIsUnconfirmedAndAnExitedOneIsNotRunning() async throws {
        // Arrange
        let probe = RunningProcessProbe(executable: URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric"))
        let child = try ProbeChild.start()

        // Act
        let alive = await probe.identify(pid: child.processIdentifier)
        child.terminate()
        child.waitUntilExit()
        let gone = await probe.identify(pid: child.processIdentifier)

        // Assert
        #expect(alive == .unconfirmed)
        #expect(gone == .notRunning)
    }

    /// `terminate` ends the process with `SIGTERM`.
    @Test func terminateSendsSigterm() async throws {
        // Arrange
        let probe = RunningProcessProbe(executable: URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric"))
        let child = try ProbeChild.start()

        // Act
        await probe.terminate(pid: child.processIdentifier)
        child.waitUntilExit()

        // Assert
        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == SIGTERM)
    }
}

/// A child process that is no application: `/bin/sleep`.
enum ProbeChild {
    /// Starts `/bin/sleep 60`.
    static func start() throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        return process
    }
}
