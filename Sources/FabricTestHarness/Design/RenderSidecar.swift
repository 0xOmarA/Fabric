/// The JSON written next to every render (DESIGN.md 5.4 step 6): the window's size, appearance, display options and
/// text size, the menus the surface offers, and for every view of the window its class, frame, visibility, glass,
/// resolved colours with their roles, text runs, symbols, accessibility and next key view.
///
/// The sidecar is the view tree in data: the audits of DESIGN.md 5.5 run over it (so they run over every render, in
/// process or later from a run folder), the geometry checks of the surface packages read frames from it, and the
/// critic reads the same frames and colours that produced the pixels.
package struct RenderSidecar: Sendable, Equatable {
    /// The render this sidecar describes.
    package let render: RenderKey
    /// The set of the matrix that asked for the render.
    package let set: RenderSet
    /// The pixels per point of the PNG (2).
    package let scale: Int
    /// The accessibility display options injected into Fabric's drawing.
    package let displayOptions: DesignDisplayOptions
    /// The transcript text size in points (`TranscriptScale`, 13 by default).
    package let transcriptTextSize: Double
    /// Whether every visible media item had loaded when the render was taken.
    package let media: MediaReadiness
    /// The window's views in depth-first order, the frame view first.
    package let views: [SidecarView]
    /// The menus the surface offers, read from `NSMenu` (open menus cannot be rendered offscreen, DESIGN.md 5.4).
    package let menus: [SidecarMenu]
    /// The view the window makes first responder when it opens (`initialFirstResponder`), where the key-view loop
    /// starts, or `nil` when the window names none.
    package let initialKeyView: Int?

    /// A sidecar from its parts.
    package init(
        render: RenderKey, set: RenderSet, scale: Int, displayOptions: DesignDisplayOptions, transcriptTextSize: Double, media: MediaReadiness,
        views: [SidecarView], menus: [SidecarMenu], initialKeyView: Int? = nil
    ) {
        self.render = render
        self.set = set
        self.scale = scale
        self.displayOptions = displayOptions
        self.transcriptTextSize = DesignJSON.hundredths(transcriptTextSize)
        self.media = media
        self.views = views
        self.menus = menus
        self.initialKeyView = initialKeyView
    }

    /// The view with `id`, or `nil` when no view has it.
    package func view(_ id: Int) -> SidecarView? {
        views.indices.contains(id) && views[id].id == id ? views[id] : views.first { $0.id == id }
    }

    /// The ancestors of `view`, nearest first.
    package func ancestors(of view: SidecarView) -> [SidecarView] {
        var chain: [SidecarView] = []
        var next = view.parent
        while let id = next, let parent = self.view(id), !chain.contains(where: { $0.id == id }) {
            chain.append(parent)
            next = parent.parent
        }
        return chain
    }
}

/// Whether the media a render shows had loaded (DESIGN.md 5.4 step 3: after 5 s the render goes ahead and says so,
/// which the rubric treats as a blocker unless the state is a loading state).
package enum MediaReadiness: String, Sendable, Equatable {
    /// Every visible media interest was satisfied.
    case ready
    /// The wait ended with media still loading.
    case pending
}

/// One view of a render's window.
package struct SidecarView: Sendable, Equatable {
    /// The view's index in the depth-first walk, the frame view being 0.
    package let id: Int
    /// The superview's index, or `nil` for the frame view.
    package let parent: Int?
    /// The class, module-qualified for Swift classes (`FabricUI.BubbleView`, `NSTextField`).
    package let className: String
    /// Where the class comes from.
    package let origin: ViewOrigin
    /// The view's `identifier`, through which views name their design region (`fabric.design.composer-container`).
    package let identifier: String?
    /// The design region the view is or hosts, read from its identifier or its class.
    package let region: DesignRegion?
    /// The frame in window points, top-left origin.
    package let frame: DesignRect
    /// Whether the view is drawn.
    package let visibility: ViewVisibility
    /// The view's own alpha.
    package let alpha: Double
    /// Whether the view is glass, and which kind.
    package let glass: GlassKind
    /// The colours the view's layer and drawing resolved, in sRGB, with the roles that produced them.
    package let colours: [SidecarColour]
    /// The text the view draws.
    package let textRuns: [SidecarTextRun]
    /// The SF Symbols the view draws.
    package let symbols: [SidecarSymbol]
    /// The view's accessibility element, when it is one.
    package let accessibility: SidecarAccessibility?
    /// The index of the view's `nextKeyView`, or `nil`.
    package let nextKeyView: Int?
    /// Whether the view is a control and can take input.
    package let control: ControlState
    /// Bubble facts, for views that draw a message bubble.
    package let bubble: SidecarBubble?

    /// A view record from its parts.
    package init(
        id: Int, parent: Int?, className: String, origin: ViewOrigin, identifier: String?, region: DesignRegion?, frame: DesignRect,
        visibility: ViewVisibility, alpha: Double, glass: GlassKind, colours: [SidecarColour], textRuns: [SidecarTextRun],
        symbols: [SidecarSymbol], accessibility: SidecarAccessibility?, nextKeyView: Int?, control: ControlState = .notAControl, bubble: SidecarBubble?
    ) {
        self.id = id
        self.parent = parent
        self.className = className
        self.origin = origin
        self.identifier = identifier
        self.region = region
        self.frame = frame
        self.visibility = visibility
        self.alpha = DesignJSON.hundredths(alpha)
        self.glass = glass
        self.colours = colours
        self.textRuns = textRuns
        self.symbols = symbols
        self.accessibility = accessibility
        self.nextKeyView = nextKeyView
        self.control = control
        self.bubble = bubble
    }
}

/// Whether a view is a control a key-view loop must reach.
package enum ControlState: String, Sendable, Equatable {
    /// Not a control (a label, a container, an image).
    case notAControl = "none"
    /// An enabled control that accepts first responder.
    case enabled
    /// A disabled control, which the loop skips.
    case disabled
}

/// Where a view's class comes from: one of the system's frameworks, or the app's own code.
package enum ViewOrigin: Sendable, Equatable {
    /// A class of a framework under `/System` (`AppKit`, `SwiftUI`).
    case system(framework: String)
    /// A class of Fabric's code or the test's own, by its Swift module (`FabricUI`).
    case app(module: String)
}

/// Whether a view is drawn.
package enum ViewVisibility: String, Sendable, Equatable {
    /// The view and every ancestor are shown.
    case shown
    /// The view itself is hidden.
    case hidden
    /// An ancestor is hidden.
    case hiddenByAncestor = "hidden-by-ancestor"
}

/// Whether a view is glass (DESIGN.md 2.9).
package enum GlassKind: Sendable, Equatable {
    /// No glass.
    case notGlass
    /// An `NSGlassEffectView` of this style (`regular`, `clear`).
    case effectView(style: String)
    /// An `NSGlassEffectContainerView`, which groups neighbouring glass.
    case container
    /// A control drawn with the glass bezel (`NSButton` `.glass`).
    case bezel
}

/// The regions DESIGN.md 5.5's `GlassAudit` knows: the hosts glass may sit in, and the content glass must never
/// descend from. A view names its region through its identifier (`fabric.design.<raw value>`); the system's
/// toolbar and table rows are recognised by class.
package enum DesignRegion: String, Sendable, Equatable, CaseIterable {
    /// The window's toolbar and titlebar (title chip, toolbar circles).
    case toolbar
    /// The composer's glass container.
    case composerContainer = "composer-container"
    /// The edit-in-place field group.
    case editFieldGroup = "edit-field-group"
    /// The host of the floating jump buttons.
    case floatingButtonHost = "floating-button-host"
    /// The details panel's top bar.
    case detailsTopBar = "details-top-bar"
    /// The details panel's tabs.
    case detailsTabs = "details-tabs"
    /// The Photos tab's bottom bar.
    case photosBottomBar = "photos-bottom-bar"
    /// The tapback picker's panel.
    case tapbackPickerPanel = "tapback-picker-panel"
    /// The photo grid's controls.
    case photoGridControls = "photo-grid-controls"
    /// The call window's controls.
    case callControls = "call-controls"
    /// The invite and preview action bar.
    case inviteBar = "invite-bar"
    /// The New Message "To:" capsule.
    case newMessageCapsule = "new-message-capsule"
    /// The transcript's document view (content: never glass).
    case transcriptDocument = "transcript-document"
    /// A table row (content: never glass).
    case tableRow = "table-row"
    /// A content card (content: never glass).
    case card
    /// The conversation header (content: never glass).
    case conversationHeader = "conversation-header"

    /// The identifier prefix through which a view names its region.
    package static let identifierPrefix = "fabric.design."

    /// Whether the region is content, which no glass may descend from, rather than a host glass may sit in.
    package var isContent: Bool {
        switch self {
        case .transcriptDocument, .tableRow, .card, .conversationHeader: true
        case .toolbar, .composerContainer, .editFieldGroup, .floatingButtonHost, .detailsTopBar, .detailsTabs, .photosBottomBar,
            .tapbackPickerPanel, .photoGridControls, .callControls, .inviteBar, .newMessageCapsule:
            false
        }
    }

    /// The identifier a view sets to name this region.
    package var identifier: String { Self.identifierPrefix + rawValue }

    /// The region an identifier names, or `nil` when it names none.
    package init?(identifier: String) {
        guard identifier.hasPrefix(Self.identifierPrefix) else {
            return nil
        }
        self.init(rawValue: String(identifier.dropFirst(Self.identifierPrefix.utf8.count)))
    }
}

/// One colour a view resolved.
package struct SidecarColour: Sendable, Equatable {
    /// What the colour paints.
    package let slot: ColourSlot
    /// The colour in sRGB.
    package let colour: SRGBColour
    /// The role that produced it: a system colour's name (`labelColor`), a named Fabric colour, or `nil` when the
    /// colour was literal.
    package let role: String?
    /// Whether the colour came from a role or a colour value, or from an image the view shows.
    package let source: ColourSource

    /// A colour record from its parts.
    package init(slot: ColourSlot, colour: SRGBColour, role: String?, source: ColourSource) {
        self.slot = slot
        self.colour = colour
        self.role = role
        self.source = source
    }
}

/// What a recorded colour paints.
package enum ColourSlot: String, Sendable, Equatable {
    /// The layer's or view's background.
    case background
    /// A border or stroke.
    case border
    /// A shape's fill.
    case fill
    /// A tint (a control's or a symbol's).
    case tint
    /// A shadow.
    case shadow
}

/// Where a recorded colour came from.
package enum ColourSource: String, Sendable, Equatable {
    /// A colour value or role.
    case colour
    /// An image the view shows (an avatar photo, a sticker), which the colour audit does not judge.
    case image
}

/// One run of text a view draws.
package struct SidecarTextRun: Sendable, Equatable {
    /// The text.
    package let text: String
    /// The font's PostScript name.
    package let font: String
    /// The point size.
    package let size: Double
    /// The weight, from -1 (ultralight) to 1 (black), 0 regular, as `NSFont.Weight` measures it.
    package let weight: Double
    /// The text's ink: the colour its attributes declare, or the drawing context's, which only the pixels show.
    package let ink: TextInk
    /// The text colour's role, when it has one.
    package let colourRole: String?
    /// Where the run is drawn, in window points.
    package let frame: DesignRect

    /// A run from its parts.
    package init(text: String, font: String, size: Double, weight: Double, ink: TextInk, colourRole: String?, frame: DesignRect) {
        self.text = text
        self.font = font
        self.size = DesignJSON.hundredths(size)
        self.weight = DesignJSON.hundredths(weight)
        self.ink = ink
        self.colourRole = colourRole
        self.frame = frame
    }

    /// Whether WCAG counts the run as large text: 18 pt and up, or 14 pt and up at bold weight, which needs 3:1
    /// instead of 4.5:1 (DESIGN.md 5.5 `ContrastSampler`).
    package var isLarge: Bool {
        size >= 18 || (size >= 14 && weight >= 0.4)
    }
}

/// Where a text run's colour comes from.
package enum TextInk: Sendable, Equatable {
    /// The colour the run's attributes declare.
    case declared(SRGBColour)
    /// The drawing context's fill colour (Core Text's "foreground colour from context"), which no attribute names: the
    /// contrast sampler reads the ink from the render's pixels.
    case context

    /// The declared colour, or `nil` for context ink.
    package var declared: SRGBColour? {
        if case .declared(let colour) = self { colour } else { nil }
    }
}

/// One SF Symbol a view draws.
package struct SidecarSymbol: Sendable, Equatable {
    /// The symbol's name (`square.and.pencil`).
    package let name: String
    /// Whether this Mac's SF Symbols hold it (`NSImage(systemSymbolName:)` returned an image).
    package let exists: SymbolPresence
    /// Where it is drawn, in window points.
    package let frame: DesignRect
    /// Its tint, when it is drawn in one colour.
    package let colour: SRGBColour?

    /// A symbol record from its parts.
    package init(name: String, exists: SymbolPresence, frame: DesignRect, colour: SRGBColour?) {
        self.name = name
        self.exists = exists
        self.frame = frame
        self.colour = colour
    }
}

/// Whether a symbol exists on this Mac.
package enum SymbolPresence: String, Sendable, Equatable {
    /// The system has the symbol.
    case present
    /// The system has no symbol of that name.
    case missing
}

/// A view's accessibility element.
package struct SidecarAccessibility: Sendable, Equatable {
    /// The role (`AXButton`).
    package let role: String
    /// The label, or `nil` when it has none.
    package let label: String?
    /// The names of its custom actions.
    package let actions: [String]

    /// An element from its parts.
    package init(role: String, label: String?, actions: [String]) {
        self.role = role
        self.label = label
        self.actions = actions
    }
}

/// The facts of a bubble that geometry and the critic read (DESIGN.md 5.4 step 6).
package struct SidecarBubble: Sendable, Equatable {
    /// The bubble's place in its run.
    package let runPosition: RunPosition
    /// Whether the bubble has a tail.
    package let tail: BubbleTail
    /// The fill's gradient stops, top first; one stop for a flat fill.
    package let fillStops: [SRGBColour]

    /// Bubble facts from their parts.
    package init(runPosition: RunPosition, tail: BubbleTail, fillStops: [SRGBColour]) {
        self.runPosition = runPosition
        self.tail = tail
        self.fillStops = fillStops
    }
}

/// A bubble's place in its run (DESIGN.md C5).
package enum RunPosition: String, Sendable, Equatable {
    /// The only bubble of its run.
    case single
    /// The first of several.
    case first
    /// Between the first and the last.
    case middle
    /// The last of several.
    case last
}

/// Whether a bubble draws a tail.
package enum BubbleTail: String, Sendable, Equatable {
    /// The tail curls under the bubble.
    case tail
    /// No tail.
    case noTail = "no-tail"
}

/// A menu a surface offers.
package struct SidecarMenu: Sendable, Equatable {
    /// The menu's title, or where it is offered (`message menu`).
    package let title: String
    /// Its items in order.
    package let items: [SidecarMenuItem]

    /// A menu from its parts.
    package init(title: String, items: [SidecarMenuItem]) {
        self.title = title
        self.items = items
    }

    /// Every item of the menu and its submenus, depth first.
    package var allItems: [SidecarMenuItem] {
        items.flatMap { [$0] + $0.submenu.flatMap(\.allItems) }
    }
}

/// One menu item.
package struct SidecarMenuItem: Sendable, Equatable {
    /// The title; a separator has none.
    package let title: String
    /// The key equivalent with its modifiers (`⌘N`), or `nil`.
    package let key: String?
    /// Whether the item was enabled when read.
    package let enabled: MenuItemState
    /// The SF Symbol of its image, when it has one.
    package let symbol: String?
    /// The items of its submenu.
    package let submenu: [SidecarMenu]

    /// An item from its parts.
    package init(title: String, key: String?, enabled: MenuItemState, symbol: String?, submenu: [SidecarMenu]) {
        self.title = title
        self.key = key
        self.enabled = enabled
        self.symbol = symbol
        self.submenu = submenu
    }
}

/// Whether a menu item could be chosen when the menu was read.
package enum MenuItemState: String, Sendable, Equatable {
    /// Enabled.
    case enabled
    /// Disabled.
    case disabled
}
