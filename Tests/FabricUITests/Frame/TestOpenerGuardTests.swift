import AppKit
import FabricTestScratchTesting
import Testing

/// The opener guard of every test process (FabricTestBeeps' `FabricTestOpener.h`, `TestOpener`): it is installed in this
/// process, and a call that would open a link opens nothing, answers as the system does when it cannot open, and is
/// reported. The links name a scheme no app handles, so even a process without the guard would open nothing.
@MainActor
@Suite
struct TestOpenerGuardTests {
    /// A link of a scheme no app on any Mac handles.
    static let nowhere = URL(string: "fabric-test-nothing-handles://guard")!

    /// The guard replaced NSWorkspace's open calls in this test process, which has AppKit.
    @Test func guardIsInstalledInATestProcessWithAppKit() {
        // Arrange
        _ = NSWorkspace.self

        // Act
        let watching = TestOpener.isWatching

        // Assert
        #expect(watching)
    }

    /// `open(_:)` and `open(_:configuration:completionHandler:)` open nothing, answer "not opened", and each is reported
    /// once, naming the call and the link.
    @Test func anOpenIsRefusedAndReported() throws {
        // Arrange
        try #require(TestOpener.isWatching, "without the guard this test would ask the system to open a link")
        var answered: (application: NSRunningApplication?, error: (any Error)?)?

        // Act
        let (opened, refused) = TestOpener.expectingRefusal {
            let opened = NSWorkspace.shared.open(Self.nowhere)
            NSWorkspace.shared.open(Self.nowhere, configuration: NSWorkspace.OpenConfiguration()) { application, error in
                answered = (application, error)
            }
            return opened
        }

        // Assert
        #expect(!opened)
        #expect(answered?.application == nil && answered?.error != nil, "the completion handler hears the refusal")
        #expect(refused.count == 2)
        #expect(refused.first?.contains("openURL: fabric-test-nothing-handles://guard") == true, "\(refused)")
        #expect(refused.last?.contains("openURL:configuration:completionHandler:") == true, "\(refused)")
    }
}
