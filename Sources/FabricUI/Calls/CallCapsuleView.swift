package import AppKit
package import FabricComponents

/// Shows the docked call bar and dispatches presses to the call currently displayed in this window.
package final class CallCapsuleView: DockedCallBar {
    /// The bar matches the space the shell reserves.
    package static var height: CGFloat { ShellRootController.dockBarHeight }
    /// Show Call Window, with the existing native call click policy.
    package let showWindowButton = CallPressableButton(frame: .zero)
    /// The current call's Leave action.
    package let endButton: CallFlatButton
    package let stopButton: CallFlatButton
    /// The window may replace the command handler on account changes.
    package var onPress: (CallControl) -> Void {
        didSet {
            endButton.onPress = onPress
            stopButton.onPress = onPress
        }
    }

    /// Binds the current call to the shared docked bar.
    package init(content: CallCapsuleContent, onPress: @escaping (CallControl) -> Void) {
        self.onPress = onPress
        let end = CallFlatButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle),
            look: .leave(radius: CallWindowLayout.controlRadius, fill: .callDockLeave), words: CallStrings.leave, onPress: onPress)
        endButton = end
        let stop = CallFlatButton(
            state: CallControlState(control: .screenShare, availability: .available, reading: .on),
            look: .translucent, words: CallStrings.stopSharing, onPress: onPress)
        stopButton = stop
        super.init(
            height: Self.height, identifier: CallRegion.callCapsule, font: CallType.dockTitle, statusFont: CallType.sharing,
            headphones: SlackGlyph.headphones.image(width: DockedCallMetrics.headphonesGlyph, label: ""),
            popOut: showWindowButton, leave: end, stopSharing: stop, actionWidths: { (end.fittingWidth, stop.fittingWidth) },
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
        show(content)
    }

    /// Refreshes the title and duration announcement for the current call.
    package func show(_ content: CallCapsuleContent) {
        let title = content.name.map(CallStrings.windowTitle(with:)) ?? CallStrings.otherAccount
        showWindowButton.toolTip = CallStrings.showCallWindow + " · " + title
        showWindowButton.setAccessibilityHelp(showWindowButton.toolTip)
        let spoken = [content.name.map(CallStrings.inCallLabel) ?? title, content.duration, content.status, content.sharing ? CallStrings.stopSharing : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        showTitle(title, status: content.status, sharing: content.sharing, spoken: spoken)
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
