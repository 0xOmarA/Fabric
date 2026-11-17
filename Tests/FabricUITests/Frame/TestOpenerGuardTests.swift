import AppKit
import FabricTestScratchTesting
import Synchronization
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
        let answered = RefusedOpenAnswer()

        // Act
        let (opened, refused) = TestOpener.expectingRefusal {
            let opened = NSWorkspace.shared.open(Self.nowhere)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.open(Self.nowhere, configuration: configuration) { application, error in
                answered.heard.withLock { $0 = (application != nil, error != nil) }
            }
            return opened
        }

        // Assert
        #expect(!opened)
        #expect(answered.heard.withLock { $0 }.map { !$0.opened && $0.failed } == true, "the completion handler hears the refusal")
        #expect(refused.count == 2)
        #expect(refused.first?.contains("openURL: fabric-test-nothing-handles://guard") == true, "\(refused)")
        #expect(refused.last?.contains("openURL:configuration:completionHandler:") == true, "\(refused)")
    }
}

/// What a refused open's completion handler heard: whether an app opened and whether an error came.
final class RefusedOpenAnswer: Sendable {
    /// Nil until the handler runs.
    let heard = Mutex<(opened: Bool, failed: Bool)?>(nil)
}
