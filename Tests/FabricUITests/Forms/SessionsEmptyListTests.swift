import AppKit
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// A finished read that lists no session says so and offers Refresh, rather than looking like a load that never ends
/// (C-332).
@MainActor
struct SessionsEmptyListTests {
    /// The empty answer draws its own sentence and Refresh, and no loading words.
    @Test func anEmptyListSaysSoAndOffersRefresh() async {
        // Arrange
        let time = ManualTimeSource().timeSource
        let model = SessionsModel(manager: ScriptedDeviceManager(listing: .listed([])), stages: UIAStageModel(time: time), time: time)
        model.load()
        await model.settled()

        // Act
        let host = NSHostingView(rootView: SessionsView(model: model, open: { _ in }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI builds its accessibility tree once an assistive client is known to read it, as VoiceOver tells an app.
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        let labels = Self.labels(under: host)
        window.close()

        // Assert
        #expect(labels.contains(SessionsCopy.noSessions), "\(labels)")
        #expect(labels.contains(SessionsCopy.refresh), "\(labels)")
        #expect(!labels.contains(SessionsCopy.loading), "\(labels)")
    }

    /// Every accessibility label and value under `root`, as VoiceOver walks it.
    private static func labels(under root: NSObject) -> [String] {
        var found: [String] = []
        var queue: [NSObject] = [root]
        var seen = 0
        while !queue.isEmpty, seen < 2_000 {
            let node = queue.removeFirst()
            seen += 1
            for key in ["accessibilityLabel", "accessibilityValue"] {
                if let text = answer(of: node, key) as? String, !text.isEmpty {
                    found.append(text)
                }
            }
            let children = (answer(of: node, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
            queue.append(contentsOf: children)
            if let view = node as? NSView {
                queue.append(contentsOf: view.subviews)
            }
        }
        return found
    }

    /// What `node` answers for the accessibility message `key`, when it answers it.
    private static func answer(of node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }
}
