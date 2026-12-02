package import AppKit
package import FabricComponents
package import FabricCore

/// Shows the docked call bar and dispatches presses to the call currently displayed in this window.
package final class CallCapsuleView: DockedCallBar {
    /// The bar matches the space the shell reserves.
    package static var height: CGFloat { ShellRootController.dockBarHeight }
    /// Show Call Window, with the existing native call click policy.
    package let showWindowButton = CallPressableButton(frame: .zero)
    /// The current call's Leave action.
    package let endButton: CallFlatButton
    /// The window may replace the command handler on account changes.
    package var onPress: (CallControl) -> Void {
        didSet { endButton.onPress = onPress }
    }

    /// Binds the current call to the shared docked bar.
    package init(name: UserText, face: AvatarContent, duration: String, onPress: @escaping (CallControl) -> Void) {
        self.onPress = onPress
        let end = CallFlatButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle),
            look: .leave(radius: CallWindowLayout.controlRadius, fill: .callDockLeave), words: CallStrings.leave, onPress: onPress)
        endButton = end
        super.init(
            height: Self.height, identifier: CallRegion.callCapsule, font: CallType.dockTitle,
            headphones: SlackGlyph.headphones.image(width: DockedCallMetrics.headphonesGlyph, label: ""),
            popOut: showWindowButton, leave: end, fittingLeaveWidth: { end.fittingWidth },
            colours: {
                let appearance = DesignAppearance($0)
                return (
                    FabricColor.resolved(.callDockBar, in: appearance).color,
                    FabricColor.resolved(.callControlOff, in: appearance).color,
                    FabricColor.resolved(.onPrimary, in: appearance).color)
            })
        showWindowButton.title = ""
        showWindowButton.isBordered = false
        showWindowButton.imagePosition = .imageOnly
        showWindowButton.target = self
        showWindowButton.action = #selector(showCallWindow)
        showWindowButton.identifier = NSUserInterfaceItemIdentifier("callCapsule.showWindow")
        showWindowButton.image = CallGlyph.popOut(side: DockedCallMetrics.popOutGlyph, label: CallStrings.showCallWindow)
        showWindowButton.setVoiceOverLabel(CallStrings.showCallWindow)
        show(name: name, face: face, duration: duration)
    }

    /// The adapter needs the current call and its commands.
    package required init?(coder: NSCoder) { nil }

    /// Refreshes the title and duration announcement for the current call.
    package func show(name: UserText, face: AvatarContent, duration: String) {
        showWindowButton.toolTip = CallStrings.showCallWindow + " · " + CallStrings.windowTitle(with: name)
        showWindowButton.setAccessibilityHelp(showWindowButton.toolTip)
        showTitle(CallStrings.windowTitle(with: name), spoken: "\(CallStrings.inCallLabel(name)), \(duration)")
    }

    /// Hides the bar and its controls while the window exits the call.
    package func leave() {
        leaveBar()
    }

    /// Opens the active call window.
    @objc private func showCallWindow() {
        onPress(.more)
    }
}
