package import AppKit
package import SwiftUI

/// Hosts an existing native form button in a SwiftUI sheet while retaining its click and keyboard policy.
package struct NativeFormAction: NSViewRepresentable {
    /// Creates the native control with its measured face and first-click policy.
    private let makeButton: () -> NSButton
    /// Receives activation without introducing a default key.
    private let action: () -> Void

    /// Supplies the existing control and the current action.
    package init(makeButton: @escaping () -> NSButton, action: @escaping () -> Void) {
        self.makeButton = makeButton
        self.action = action
    }

    /// Connects native mouse, keyboard and VoiceOver activation.
    package func makeNSView(context: Context) -> NSButton {
        let button = makeButton()
        button.target = context.coordinator
        button.action = #selector(Target.pressed)
        return button
    }

    /// Follows the form's current action and enabled state.
    package func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = context.environment.isEnabled
    }

    /// The native button fits its title or glyph.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    /// Retains the target while the view is on screen.
    package func makeCoordinator() -> Target {
        Target(action: action)
    }

    /// Holds the action through SwiftUI updates.
    package final class Target: NSObject {
        /// The current action.
        var action: () -> Void

        /// Receives the first action.
        init(action: @escaping () -> Void) {
            self.action = action
        }

        /// Runs the active action on a native press.
        @objc func pressed() {
            action()
        }
    }
}
