package import AppKit
package import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// Connects the transient form confirmation to the window's pointer reach and clock.
package final class ToastView: AppKitToastView, PointerHoverable {
    /// The hover that holds the departure: only where the pointer is over the toast and nothing lies over it.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// Whether the pointer is over the toast.
    package private(set) var isHovered = false
    /// Hears the pointer come over the toast and leave it.
    package var onHover: (Bool) -> Void = { _ in }

    /// The pointer came over the toast or left it.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
        onHover(hovered)
    }
    /// What the toast confirms.
    package let toast: Toast
    private var follow: (() -> Void)?

    /// Use the whole confirmation as one link, including its margins.
    func offerDestination(inline: Bool, contrast: ContrastSetting, follow: @escaping () -> Void) {
        self.follow = follow
        let link = ContentLinkButton(
            title: label.stringValue, font: label.font ?? ContentLinkButton.standardFont,
            ink: inline ? .theme(.railGlyph) : .fixed(.glassLabel), trailingSymbol: SymbolUse(.chevronRight, 10, .semibold))
        link.contrast = contrast
        if inline {
            // The link already includes its arrow. Don't reserve the capsule's
            // icon slot and padding at the expense of covering a message.
            capsule.isHidden = true
            setFrameSize(CGSize(width: link.intrinsicContentSize.width + 12, height: bounds.height))
        }
        link.frame = bounds
        link.target = self
        link.action = #selector(openDestination)
        link.activatesFocusedReturn = true
        link.setAccessibilityLabel(label.stringValue)
        link.setAccessibilityHelp(toast == .resumeInNewMessage ? L10n.newMessageResumeDraft() : L10n.draftsPageViewRoom())
        label.isHidden = true
        symbol.isHidden = true
        addSubview(link)
    }

    @objc private func openDestination() {
        guard !isHiddenOrHasHiddenAncestor, let window = ShellWindow.holding(self), !window.isUnderSheet else { return }
        follow?()
    }

    /// Applies the host's current display and appearance options to the toast face.
    package init(_ toast: Toast, text: String, transparency: TransparencySetting, appearance: DesignAppearance, inline: Bool = false) {
        self.toast = toast
        let contrast = ContrastSetting(appearance)
        let material: AppKitToastView.Material
        switch transparency {
        case .standard:
            material = .glass
        case .reduced:
            material = .opaque { native in
                let current = DesignAppearance(native, contrast: contrast)
                return (FabricColor.resolved(.floatingPillOpaque, in: current).color, FabricColor.resolved(.hairline, in: current).color)
            }
        }
        let ink = inline ? FabricColor.color(.railGlyph) : FabricColor.color(.glassLabel)
        let image = FabricSymbol.image(SymbolUse(toast.symbol, 13))
        super.init(text: text, font: FabricFont.font(size: 13, weight: .semibold, design: .standard),
                   image: inline ? image.map { BandSearchField.tinted($0, ink) } : image, ink: ink,
                   material: inline ? .inline : material, initialAppearance: appearance.appearance)
        pointerHover.install(on: self)
    }

    /// How long a toast stays (C70: 2.5 s, paused while the pointer is over it).
    package static let onScreen: Duration = .milliseconds(2_500)
    /// The gap above the composer or join bar.
    package static let aboveComposer: CGFloat = 12
}

/// The only actions that show a toast (C70, `toastsOnlyForTheListedActions`). Errors are never toasts.
nonisolated package enum Toast: Sendable, Hashable {
    /// Copy Link and Copy Link to Conversation: "Link copied".
    case linkCopied
    /// A direct link to one message rather than the conversation.
    case messageLinkCopied
    /// The file reached the chosen destination.
    case fileSaved
    /// A code block's copy button: "Copied".
    case codeCopied
    /// Forward… to another conversation: "Forwarded to design-review".
    case forwarded(destination: String)
    /// A withdrawn request to join, after its room disappears from the list.
    case joinRequestWithdrawn
    /// A declined invitation the server took, after its room leaves the window.
    case invitationDeclined
    /// Text typed during a jump could not safely go into a room.
    case resumeInNewMessage
    /// The target changed while a reaction picker was open.
    case reactionTargetGone
    case reactionTargetChanged

    /// The toast's words, from the string table.
    package var text: String {
        switch self {
        case .linkCopied: L10n.designToastLinkCopied()
        case .messageLinkCopied: L10n.designToastMessageLinkCopied()
        case .codeCopied: L10n.designToastCopied()
        case .fileSaved: L10n.designToastFileSaved()
        case .forwarded(let destination): L10n.designToastForwarded(destination: destination)
        case .joinRequestWithdrawn: L10n.designToastJoinRequestWithdrawn()
        case .invitationDeclined: L10n.designToastInvitationDeclined()
        case .resumeInNewMessage: L10n.designToastResumeInNewMessage()
        case .reactionTargetGone: L10n.reactionTargetGone()
        case .reactionTargetChanged: L10n.reactionTargetChanged()
        }
    }

    package var symbol: SymbolName {
        switch self {
        case .linkCopied, .messageLinkCopied: .link
        case .codeCopied: .docOnDoc
        case .forwarded: .arrowshapeTurnUpRight
        case .resumeInNewMessage: .squareAndPencil
        case .joinRequestWithdrawn, .invitationDeclined, .fileSaved: .checkmark
        case .reactionTargetGone, .reactionTargetChanged: .infoCircle
        }
    }
}

/// Shows one toast at a time over a card (C70): a new toast replaces the one showing (`toastReplacesThePreviousOne`),
/// each is announced at medium priority (`toastIsAnnounced`), and each leaves after `ToastView.onScreen` on the clock
/// the presenter is given, never on a timer of its own. While the pointer is over the toast its departure is held; when
/// the pointer leaves, the toast stays a whole `ToastView.onScreen` again, so it never vanishes under the reader.
@MainActor
package final class ToastPresenter {
    /// Where the toast is placed: the card's floating-controls view.
    package let host: NSView
    /// Turns a toast into its words.
    package let words: (Toast) -> String
    /// Schedules the toast's departure on the injected clock; returns what cancels it.
    package let schedule: (Duration, @escaping @MainActor () -> Void) -> ToastDeparture
    /// Posts the announcement (production: `NSAccessibility.post(element:notification:userInfo:)`).
    package let announce: (String) -> Void
    /// The toast showing now.
    package private(set) var showing: ToastView?
    private var departure: ToastDeparture?

    /// A presenter over `host`; the words default to the string table's.
    package init(
        host: NSView, words: @escaping (Toast) -> String = { $0.text }, schedule: @escaping (Duration, @escaping @MainActor () -> Void) -> ToastDeparture,
        announce: @escaping (String) -> Void
    ) {
        self.host = host
        self.words = words
        self.schedule = schedule
        self.announce = announce
    }

    /// Prefer the unused part of the title bar when the confirmation fits there.
    package func show(
        _ toast: Toast, bottomInset: CGFloat, options: DisplayOptions, band: ToolbarBandView? = nil, follow: (() -> Void)? = nil
    ) {
        dismiss()
        let text = words(toast)
        let appearance = DesignAppearance(host.effectiveAppearance, contrast: options.contrast)
        func makeView(inline: Bool) -> ToastView {
            let view = ToastView(toast, text: text, transparency: options.transparency, appearance: appearance, inline: inline)
            if let follow {
                view.offerDestination(inline: inline, contrast: options.contrast) { [weak self, weak view] in
                    guard let self, let view, self.showing === view else { return }
                    self.dismiss()
                    follow()
                }
            }
            return view
        }
        var view = makeView(inline: band != nil)
        if band?.placeConfirmation(view) != true {
            if band != nil { view = makeView(inline: false) }
            view.frame.origin = CGPoint(x: ((host.bounds.width - view.frame.width) / 2).rounded(), y: bottomInset + ToastView.aboveComposer)
            host.addSubview(view)
        }
        showing = view
        announce(text)
        view.onHover = { [weak self, weak view] hovered in
            guard let self, let view, self.showing === view else {
                return
            }
            if hovered {
                self.departure?.cancel()
                self.departure = nil
            } else {
                self.scheduleDeparture(of: view)
            }
        }
        scheduleDeparture(of: view)
    }

    /// Schedules `view`'s departure after `ToastView.onScreen`, in place of any scheduled.
    private func scheduleDeparture(of view: ToastView) {
        departure?.cancel()
        departure = schedule(ToastView.onScreen) { [weak self, weak view] in
            guard let self, let view, self.showing === view, !view.isHovered else {
                return
            }
            if let key = ShellWindow.holding(view)?.firstResponder as? NSView, key.isDescendant(of: view) {
                self.scheduleDeparture(of: view)
                return
            }
            self.dismiss()
        }
    }

    /// Removes the toast showing.
    package func dismiss() {
        departure?.cancel()
        departure = nil
        showing?.removeFromSuperview()
        showing = nil
    }
}

/// Cancels a scheduled toast departure.
@MainActor
package struct ToastDeparture {
    /// The cancellation.
    package let cancel: () -> Void

    /// A departure cancelled by `cancel`.
    package init(cancel: @escaping () -> Void) {
        self.cancel = cancel
    }
}
