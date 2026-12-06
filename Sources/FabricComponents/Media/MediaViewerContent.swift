package import AppKit

/// Display facts for the current viewer item, with localization supplied by the host.
package struct MediaViewerContent {
    /// The file title.
    package let name: String
    /// The header's first line in place of the file title, the sender's name in Slack's viewer.
    package let heading: String?
    /// The sender and time line.
    package let subtitle: String
    /// The conversation the subtitle names, which it marks with the conversation's glyph.
    package let place: MediaViewerPlace?
    /// The viewer's accessibility group name.
    package let accessibilityLabel: String
    /// The optional accessible image description.
    package let caption: String?
    /// The dimensions declared by the sender, when supplied.
    package let size: CGSize?
    /// Whether zoom and image actions are applicable.
    package let isImage: Bool
    /// The title shown if the original fails.
    package let failureTitle: String
    /// Actions the source can perform for this item.
    package let actions: Set<MediaViewerCommand>
    /// Formats the image's zoom for accessibility.
    let zoomLabel: (MediaViewerZoom) -> String
    /// Formats the item's position for accessibility.
    let placeLabel: (Int, Int) -> String

    /// The host prepares the caption and action availability before opening an item.
    package init(
        name: String, subtitle: String, accessibilityLabel: String, caption: String?, size: CGSize?, isImage: Bool,
        failureTitle: String, actions: Set<MediaViewerCommand>, zoomLabel: @escaping (MediaViewerZoom) -> String,
        placeLabel: @escaping (Int, Int) -> String, heading: String? = nil, place: MediaViewerPlace? = nil
    ) {
        self.name = name
        self.heading = heading
        self.place = place
        self.subtitle = subtitle
        self.accessibilityLabel = accessibilityLabel
        self.caption = caption
        self.size = size
        self.isImage = isImage
        self.failureTitle = failureTitle
        self.actions = actions
        self.zoomLabel = zoomLabel
        self.placeLabel = placeLabel
    }
}

/// The conversation a viewer's file was shared in.
package struct MediaViewerPlace: Equatable, Sendable {
    /// The conversation's name.
    package let name: String
    /// Whether it is private, marked with a lock in place of the hash.
    package let isPrivate: Bool

    /// A place named `name`.
    package init(name: String, isPrivate: Bool) {
        self.name = name
        self.isPrivate = isPrivate
    }
}

/// Visual states of an open viewer item.
package enum MediaViewerDisplayState: Equatable {
    /// A fraction if the original's size is known, otherwise indeterminate.
    case loading(Double?)
    /// The original is ready.
    case shown
    /// The original failed and may offer a retry.
    case failed(reason: String, canRetry: Bool)

    /// Whether a retained preview needs the failure veil.
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Type roles for a viewer, resolved by the host's font tokens.
package struct MediaViewerFonts {
    /// Filename in the header.
    let title: NSFont
    /// Sender and time, and the failure explanation.
    let secondary: NSFont
    /// Failure heading.
    let failure: NSFont

    /// Uses the C71 title, secondary and failure types.
    package init(title: NSFont, secondary: NSFont, failure: NSFont) {
        self.title = title
        self.secondary = secondary
        self.failure = failure
    }
}

/// Appearance-dependent colour roles for the media viewer.
package struct MediaViewerPalette {
    /// The opaque field beneath the picture.
    let backdrop: NSColor
    /// Text and control glyphs over the dark viewer.
    let text: NSColor
    /// Subtitle and failure explanation ink.
    let secondaryText: NSColor
    /// The loading bar track.
    let progressTrack: NSColor
    /// The translucent plate under Play.
    let playFill: NSColor
    /// The solid replacement for glass under Reduce Transparency.
    let opaqueGlass: NSColor
    /// The border of the reduced-transparency shape.
    let glassEdge: NSColor
    /// The veil preserving contrast over a bright failed preview.
    let failureVeil: NSColor
    /// The panel's fill under the picture.
    let panel: NSColor
    /// The panel's edge.
    let ring: NSColor
    /// The dimming over the blurred backing.
    let backingDim: NSColor
    /// The header and footer gradients' darkest end.
    let shade: NSColor
    /// The tools' glyphs.
    let tool: NSColor
    /// The zoom group's edge.
    let toolEdge: NSColor
    /// The scrim over the app round the panel.
    let scrim: NSColor

    /// Resolves all roles in one appearance before layout.
    package init(
        backdrop: NSColor, text: NSColor, secondaryText: NSColor, progressTrack: NSColor, playFill: NSColor,
        opaqueGlass: NSColor, glassEdge: NSColor, increasedContrast: Bool = false,
        panel: NSColor = NSColor(srgbRed: 26 / 255, green: 29 / 255, blue: 33 / 255, alpha: 1),
        ring: NSColor = NSColor(srgbRed: 209 / 255, green: 210 / 255, blue: 211 / 255, alpha: 0.1),
        backingDim: NSColor = NSColor.black.withAlphaComponent(0.6),
        shade: NSColor = NSColor(srgbRed: 29 / 255, green: 28 / 255, blue: 29 / 255, alpha: 0.6),
        tool: NSColor = NSColor(srgbRed: 185 / 255, green: 186 / 255, blue: 189 / 255, alpha: 1),
        toolEdge: NSColor = NSColor(srgbRed: 64 / 255, green: 64 / 255, blue: 64 / 255, alpha: 0.68),
        scrim: NSColor = NSColor.black.withAlphaComponent(0.4)
    ) {
        self.panel = panel
        self.ring = ring
        self.backingDim = backingDim
        self.shade = shade
        self.tool = tool
        self.toolEdge = toolEdge
        self.scrim = scrim
        self.backdrop = backdrop
        self.text = text
        self.secondaryText = secondaryText
        self.progressTrack = progressTrack
        self.playFill = playFill
        self.opaqueGlass = opaqueGlass
        self.glassEdge = glassEdge
        let opacity = increasedContrast ? MediaViewerMetrics.increasedFailureVeilOpacity : MediaViewerMetrics.failureVeilOpacity
        self.failureVeil = NSColor.black.withAlphaComponent(opacity)
    }
}
