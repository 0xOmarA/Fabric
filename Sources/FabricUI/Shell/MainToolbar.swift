package import AppKit
internal import FabricComponents
internal import Foundation
internal import FabricStrings

/// The main window's compact toolbar (DESIGN.md 3.3.2): the band's controls as Slack's title bar draws them (plain
/// Back and Forward arrows, the search field from the conversation's leading edge, and Help at the trailing end). No
/// Show Sidebar and no history clock; the title is the conversation header's, and calls are the header's call split
/// button and the docked call bar: Slack's title bar carries nothing for a huddle (`huddles/038`, `huddles/031`), so
/// neither does this one, and a call's ticking duration never touches the toolbar.
///
/// The controls are one toolbar item, `ToolbarBandView`, that fills the toolbar and places its parts by the window's
/// geometry; nothing in it is glass, as nothing in Slack's title bar is.
///
/// ```swift
/// let toolbar = MainToolbar()
/// window.toolbar = toolbar.toolbar
/// toolbar.apply(.shown)
/// toolbar.history(ToolbarNavigation(back: .enabled, forward: .disabled))
/// ```
package final class MainToolbar: NSObject, NSToolbarDelegate {
    /// The toolbar.
    package let toolbar: NSToolbar
    /// The band's controls.
    package let band = ToolbarBandView()
    /// The search field.
    package var searchField: BandSearchField {
        band.searchField
    }
    /// The window the toolbar is in.
    package weak var window: NSWindow? {
        didSet {
            configureMountedBand()
        }
    }
    /// What the toolbar shows.
    package private(set) var state = ToolbarState.shown
    /// Full screen draws the band inside the field, over the same background as the panes.
    private var bandInContent = false
    private lazy var nativeBandSizing = [
        band.heightAnchor.constraint(equalToConstant: ToolbarBandView.controlHeight),
        band.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
    ]
    /// Whether Back and Forward have somewhere to go.
    package private(set) var navigation = ToolbarNavigation(back: .disabled, forward: .disabled)
    /// How often the toolbar brought its items to its state: once when it is built and once for each `apply`.
    package private(set) var rebuilds = 0
    /// While the window's account is locked the search field and Back and Forward are disabled ([S20]), the field drawn
    /// at the system's disabled opacity.
    package var isLocked = false {
        didSet {
            applyRest()
        }
    }

    /// While the media viewer shows, the toolbar rests under it (B-120): the search field, Back, Forward and Help take
    /// no click, as Slack's picture viewer owns its window, so a click there neither opens search over the picture nor
    /// closes the picture; ⌘F, a command, still closes the viewer and opens search.
    package var restsUnderViewer = false {
        didSet {
            applyRest()
        }
    }

    /// Enables the search field, Back, Forward and Help for the account's lock and the viewer.
    private func applyRest() {
        let resting = isLocked || restsUnderViewer
        searchField.isEnabled = !resting
        searchField.alphaValue = resting ? RailView.lockedAlpha : 1
        band.help.isEnabled = !restsUnderViewer
        applyNavigation()
    }

    /// The band: Back and Forward, the search field and Help.
    package static let bandItem = NSToolbarItem.Identifier("fabric.toolbar.band")

    /// A toolbar showing no call.
    override package init() {
        // Each window's toolbar is its own: toolbars sharing an identifier form a family whose items AppKit keeps in step.
        toolbar = NSToolbar(identifier: "FabricMainToolbar-\(UUID().uuidString)")
        super.init()
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        searchField.setVoiceOverLabel(L10n.toolbarSearch())
        band.onMove = { [weak self] in
            self?.configureMountedBand()
        }
        rebuild()
    }

    /// AppKit wraps the band in its toolbar item viewer, an accessibility group of its own with no name (an item's
    /// label names its viewer only when the item's view is one control) and AppKit's "Remove from toolbar" action. The
    /// viewer is taken out of the accessibility tree whenever the band moves into one in the toolbar's window, and when
    /// the toolbar learns its window, so VoiceOver reaches Back, Forward, the search field and Help directly in the
    /// toolbar, as 3.32.2 lists them. Reapply the titlebar background treatment when AppKit rebuilds the toolbar.
    private func configureMountedBand() {
        guard let window else { return }
        (window as? ShellWindow)?.showFieldThroughTitlebar()
        guard let content = window.contentView, !band.isDescendant(of: content),
            let frame = content.ancestorShared(with: band), let viewer = Self.view(holding: band, under: frame, outside: content)
        else {
            return
        }
        viewer.setAccessibilityElement(false)
    }

    /// The view under `root`, outside `content`, whose subviews hold `view`.
    private static func view(holding view: NSView, under root: NSView, outside content: NSView) -> NSView? {
        var pending = [root]
        while let candidate = pending.popLast() {
            if candidate.subviews.contains(where: { $0 === view }) {
                return candidate
            }
            pending += candidate.subviews.filter { $0 !== content }
        }
        return nil
    }

    /// The identifiers the toolbar holds in `state`, in order.
    package static func identifiers(for state: ToolbarState) -> [NSToolbarItem.Identifier] {
        switch state {
        case .hidden: []
        case .shown: [bandItem]
        }
    }

    /// Shows `state`.
    package func apply(_ state: ToolbarState) {
        self.state = state
        rebuild()
    }

    /// AppKit can give its full-screen toolbar a separate background, so place the same controls over the field.
    package func useFullScreenField(_ field: FieldView?) {
        let inContent = field != nil
        guard bandInContent != inContent else { return }
        bandInContent = inContent
        band.setAccessibilityElement(inContent)
        band.setAccessibilityRole(inContent ? .toolbar : nil)
        if let field {
            rebuild()
            window?.toolbar = nil
            NSLayoutConstraint.deactivate(nativeBandSizing)
            band.translatesAutoresizingMaskIntoConstraints = true
            let height = ToolbarBandView.controlHeight
            let top = ((FabricMetric[.toolbarBand] - height) / 2).rounded()
            band.frame = NSRect(x: 0, y: top, width: field.bounds.width, height: height)
            band.autoresizingMask = [.width, .maxYMargin]
            field.addSubview(band, positioned: .below, relativeTo: nil)
        } else {
            band.removeFromSuperview()
            rebuild()
            window?.toolbar = toolbar
        }
    }

    /// Enables Back and Forward by where the window's history can go.
    package func history(_ navigation: ToolbarNavigation) {
        self.navigation = navigation
        applyNavigation()
    }

    /// The identifiers the toolbar holds now.
    package var currentIdentifiers: [NSToolbarItem.Identifier] {
        toolbar.items.map(\.itemIdentifier)
    }

    /// The item of `identifier` if the toolbar holds it.
    package func item(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        toolbar.items.first { $0.itemIdentifier == identifier }
    }

    /// Brings the toolbar's items to the state.
    private func rebuild() {
        rebuilds += 1
        let wanted = bandInContent ? [] : Self.identifiers(for: state)
        band.isHidden = bandInContent && state == .hidden
        toolbar.isVisible = !wanted.isEmpty
        if currentIdentifiers != wanted {
            while !toolbar.items.isEmpty {
                toolbar.removeItem(at: 0)
            }
            for (index, identifier) in wanted.enumerated() {
                toolbar.insertItem(withItemIdentifier: identifier, at: index)
            }
        }
        applyNavigation()
    }

    /// Back and Forward's enabled states; a disabled arrow draws at 42 percent.
    private func applyNavigation() {
        band.back.isEnabled = !isLocked && !restsUnderViewer && navigation.back == .enabled
        band.forward.isEnabled = !isLocked && !restsUnderViewer && navigation.forward == .enabled
    }

    // MARK: NSToolbarDelegate

    /// Builds the item of `itemIdentifier`.
    package func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.bandItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.isBordered = false
            item.label = ""
            item.visibilityPriority = .high
            // A lower bound alone lets the toolbar stretch the band over the room it has (an upper bound, even a large
            // one, makes it measure the band at nothing).
            band.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate(nativeBandSizing)
            item.view = band
            item.autovalidates = false
            return item
        default:
            return nil
        }
    }

    /// The items the toolbar may hold.
    package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.bandItem]
    }

    /// The items of the state.
    package func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.identifiers(for: state)
    }
}

/// What the toolbar shows.
nonisolated package enum ToolbarState: Sendable, Equatable {
    /// Nothing: the store cannot open and the toolbar is hidden ([S31]).
    case hidden
    /// The band of 3.3.2.
    case shown
}

/// Whether Back and Forward have somewhere to go.
nonisolated package struct ToolbarNavigation: Sendable, Equatable {
    /// Back.
    package let back: ItemEnablement
    /// Forward.
    package let forward: ItemEnablement

    /// Back and Forward as given.
    package init(back: ItemEnablement, forward: ItemEnablement) {
        self.back = back
        self.forward = forward
    }
}

/// Whether an item can be used now.
nonisolated package enum ItemEnablement: Sendable, Hashable {
    /// Enabled.
    case enabled
    /// Disabled.
    case disabled
}

/// What the conversation's call button offers (DESIGN.md 3.29's placing fact, [D26]): drawn by the header's call split
/// button, and its menu mirrors the Conversation menu's call items.
nonisolated package enum CallToolbarItem: Sendable, Hashable {
    /// No call can be placed here: the button is absent.
    case hidden
    /// The placing menu (Video Call, Voice Call, Share My Screen…).
    case menu(ItemEnablement)
    /// A call in this conversation rings or runs: the button joins it.
    case join(JoinItem)
}

/// The Join state of the call button.
nonisolated package struct JoinItem: Sendable, Hashable {
    /// What pressing it does.
    package let purpose: JoinPurpose
    /// Whether it can be pressed.
    package let enablement: ItemEnablement
    /// Whether the call under way has negotiated video: the in-call button draws `video.fill`, else `phone.fill`.
    package let video: Bool

    /// A Join item for `purpose`, `enablement`, of a call with video when `video` holds.
    package init(purpose: JoinPurpose, enablement: ItemEnablement, video: Bool = false) {
        self.purpose = purpose
        self.enablement = enablement
        self.video = video
    }
}

/// What the Join state does.
nonisolated package enum JoinPurpose: Sendable, Hashable {
    /// Answers the call ringing for the user, as the ring mirror's Accept does.
    case answer
    /// Brings the call window forward, as Window › Call Window does.
    case showCall
}
