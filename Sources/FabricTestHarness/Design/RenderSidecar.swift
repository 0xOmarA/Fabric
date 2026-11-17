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
    /// Whether the window was rendered as the key window.
    package let keyState: DesignKeyState
    /// The live scroll edge styles of the window's accessories, read before the render forced them hard.
    package let scrollEdges: [SidecarScrollEdge]
    /// The field and list wash as drawn, for a main window; `nil` for a window without the field.
    package let field: SidecarField?
    /// The toolbar items drawn with the `.prominent` style.
    package let toolbarTints: [SidecarToolbarTint]
    /// The text the render draws that no view's text runs hold: each text, button and heading of every SwiftUI hosting
    /// view (whose views leave no runs), in its accessibility tree's order, and each empty field's placeholder.
    package let drawnText: [SidecarDrawnText]

    /// A sidecar from its parts.
    package init(
        render: RenderKey, set: RenderSet, scale: Int, displayOptions: DesignDisplayOptions, transcriptTextSize: Double, media: MediaReadiness,
        views: [SidecarView], menus: [SidecarMenu], initialKeyView: Int? = nil, keyState: DesignKeyState = .key, scrollEdges: [SidecarScrollEdge] = [],
        field: SidecarField? = nil, toolbarTints: [SidecarToolbarTint] = [], drawnText: [SidecarDrawnText] = []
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
        self.keyState = keyState
        self.scrollEdges = scrollEdges
        self.field = field
        self.toolbarTints = toolbarTints
        self.drawnText = drawnText
    }

    /// The sidecar with its views replaced, every other fact kept (a test plants a mistake in one view this way).
    package func replacing(views: [SidecarView]) -> RenderSidecar {
        RenderSidecar(
            render: render, set: set, scale: scale, displayOptions: displayOptions, transcriptTextSize: transcriptTextSize, media: media, views: views,
            menus: menus, initialKeyView: initialKeyView, keyState: keyState, scrollEdges: scrollEdges, field: field, toolbarTints: toolbarTints,
            drawnText: drawnText)
    }

    /// The nearest region named by `view` or its ancestors, and the view naming it, or `nil` when none names one.
    package func nearestRegion(of view: SidecarView) -> SidecarView? {
        ([view] + ancestors(of: view)).first { $0.region != nil }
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
    /// The glass element's facts, for glass views, containers and bezels (revision 3).
    package let glassFacts: SidecarGlassFacts?
    /// The layer's shadows, borders and filters, the view's vibrancy and whether it is a material.
    package let layer: SidecarLayerFacts
    /// Whether the view is a table row, and whether it is selected: `ThemeDriftCheck` samples the selected row's fill
    /// (2.6.13), which a row draws itself or through a fill view of its own.
    package let row: RowSelection

    /// A view record from its parts.
    package init(
        id: Int, parent: Int?, className: String, origin: ViewOrigin, identifier: String?, region: DesignRegion?, frame: DesignRect,
        visibility: ViewVisibility, alpha: Double, glass: GlassKind, colours: [SidecarColour], textRuns: [SidecarTextRun],
        symbols: [SidecarSymbol], accessibility: SidecarAccessibility?, nextKeyView: Int?, control: ControlState = .notAControl, bubble: SidecarBubble?,
        glassFacts: SidecarGlassFacts? = nil, layer: SidecarLayerFacts = .plain, row: RowSelection = .notARow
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
        self.glassFacts = glassFacts
        self.layer = layer
        self.row = row
    }

    /// The record with its text runs replaced, every other fact kept (a test plants a mistake in one fact this way).
    package func replacing(textRuns: [SidecarTextRun]) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: className, origin: origin, identifier: identifier, region: region, frame: frame, visibility: visibility,
            alpha: alpha, glass: glass, colours: colours, textRuns: textRuns, symbols: symbols, accessibility: accessibility, nextKeyView: nextKeyView,
            control: control, bubble: bubble, glassFacts: glassFacts, layer: layer, row: row)
    }

    /// The record with its colours replaced, every other fact kept.
    package func replacing(colours: [SidecarColour]) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: className, origin: origin, identifier: identifier, region: region, frame: frame, visibility: visibility,
            alpha: alpha, glass: glass, colours: colours, textRuns: textRuns, symbols: symbols, accessibility: accessibility, nextKeyView: nextKeyView,
            control: control, bubble: bubble, glassFacts: glassFacts, layer: layer, row: row)
    }
}

/// Whether a view is a table row (`NSTableRowView`) and whether the table selected it.
package enum RowSelection: String, Sendable, Equatable {
    /// Not a table row.
    case notARow = "none"
    /// A row the table has not selected.
    case unselected
    /// The selected row.
    case selected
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

/// The design regions of DESIGN.md 5.5 (revision 3): the hosts glass may sit in, the content glass must never sit in,
/// and the regions retired with the Messages look. A view names its region through its identifier
/// (`fabric.design.<raw value>`); the system's toolbar and table rows are recognised by class. `GlassAudit` reads
/// regions, not class names, so a component that moves into the wrong container is caught wherever it moves.
package enum DesignRegion: String, Sendable, Equatable, CaseIterable {
    /// The window's toolbar and titlebar (host).
    case toolbar
    /// The conversation header's capsules: facepile, actions and the call split button (host).
    case headerCapsules = "header-capsules"
    /// The side card's header capsule (host).
    case sideCardHeader = "side-card-header"
    /// A card's view for the hover bar, the jump pills, the floating date pill and toasts (host).
    case floatingControls = "floating-controls"
    /// A card's bottom accessory: the composer and the bars that replace it (host).
    case bottomAccessory = "bottom-accessory"
    /// The editor on the row being edited in place (host).
    case editedRowEditor = "edited-row-editor"
    /// The list pane's host of the "Unread mentions" capsule (host).
    case listCapsuleHost = "list-capsule-host"
    /// The docked call bar along the main window's foot (content: solid, as Slack's, 3.25.2).
    case callCapsule = "call-capsule"
    /// The call window's controls (host).
    case callControls = "call-controls"
    /// The audio call window's controls (host, 2.9.2).
    case callAudioControls = "call-audio-controls"
    /// The ended call window's actions (host, 2.9.2).
    case callEndedActions = "call-ended-actions"
    /// The ring mirror (content: Slack's solid invitation card, 3.25.3).
    case ringMirror = "ring-mirror"
    /// The photo grid's controls (host).
    case photoGridControls = "photo-grid-controls"
    /// The media viewer's actions, More and Close (host, C71).
    case mediaViewerControls = "media-viewer-controls"
    /// The media viewer's previous and next arrows (host, C71).
    case mediaViewerPaging = "media-viewer-paging"
    /// The media viewer's zoom capsule (host, C71).
    case mediaViewerZoom = "media-viewer-zoom"
    /// The media viewer's Try Again (host, C71).
    case mediaViewerRetry = "media-viewer-retry"
    /// The field (content).
    case field
    /// The rail (content).
    case rail
    /// The list pane (content).
    case listPane = "list-pane"
    /// A card (content).
    case card
    /// A card's scrolling document view (content).
    case cardDocument = "card-document"
    /// A table row (content).
    case tableRow = "table-row"
    /// The conversation header's title row and tab row (content).
    case conversationHeader = "conversation-header"
    /// A sheet's content (content).
    case sheetContent = "sheet-content"
    /// The Settings window (content).
    case settingsWindow = "settings-window"
    /// One of the Settings window's Appearance examples (3.24.9), which draw the real components and so the theme's
    /// colours (content).
    case settingsExample = "settings-example"
    /// Retired with the Messages look: the composer's container.
    case composerContainer = "composer-container"
    /// Retired: the edit-in-place field group.
    case editFieldGroup = "edit-field-group"
    /// Retired: the floating button host.
    case floatingButtonHost = "floating-button-host"
    /// Retired: the details panel's top bar.
    case detailsTopBar = "details-top-bar"
    /// Retired: the details panel's tabs.
    case detailsTabs = "details-tabs"
    /// Retired: the Photos tab's bottom bar.
    case photosBottomBar = "photos-bottom-bar"
    /// Retired: the tapback picker's panel.
    case tapbackPickerPanel = "tapback-picker-panel"
    /// Retired: the invite bar.
    case inviteBar = "invite-bar"
    /// Retired: the New Message capsule.
    case newMessageCapsule = "new-message-capsule"
    /// Retired: the transcript's document view.
    case transcriptDocument = "transcript-document"

    /// The identifier prefix through which a view names its region.
    package static let identifierPrefix = "fabric.design."

    /// Which of 5.5's three kinds the region is.
    package var kind: DesignRegionKind {
        switch self {
        case .toolbar, .headerCapsules, .sideCardHeader, .floatingControls, .bottomAccessory, .editedRowEditor, .listCapsuleHost, .callControls,
            .callAudioControls, .callEndedActions, .photoGridControls, .mediaViewerControls, .mediaViewerPaging, .mediaViewerZoom, .mediaViewerRetry:
            .host
        case .field, .rail, .listPane, .card, .cardDocument, .tableRow, .conversationHeader, .sheetContent, .settingsWindow, .settingsExample,
            .callCapsule, .ringMirror:
            .content
        case .composerContainer, .editFieldGroup, .floatingButtonHost, .detailsTopBar, .detailsTabs, .photosBottomBar, .tapbackPickerPanel,
            .inviteBar, .newMessageCapsule, .transcriptDocument:
            .retired
        }
    }

    /// Whether the region is content, which no glass may sit in.
    package var isContent: Bool { kind == .content }

    /// The identifier a view sets to name this region.
    package var identifier: String { Self.identifierPrefix + rawValue }

    /// The region an identifier names, or `nil` when it names none. An identifier may name a region and a geometry
    /// part together, as space-separated words (`fabric.design.card fabric.part.right-card`).
    package init?(identifier: String) {
        guard let word = identifier.split(separator: " ").first(where: { $0.hasPrefix(Self.identifierPrefix) }) else {
            return nil
        }
        self.init(rawValue: String(word.dropFirst(Self.identifierPrefix.utf8.count)))
    }
}

/// The parts of a window the geometry check measures that neither a class nor a region names (DESIGN.md 5.5): a view
/// names its part through a word of its identifier, `fabric.part.<part>`, beside its region's word where it has one,
/// so the check finds the part wherever a package builds it. A part a window does not have is not judged.
package enum GeometryPart: String, Sendable, Equatable, CaseIterable {
    /// A rail tile: the account tile, a tab tile, a space tile, the own avatar.
    case railTile = "rail-tile"
    /// A rail tab tile, whose pitch the check reads.
    case railTab = "rail-tab"
    /// A rail space tile, whose pitch the check reads.
    case railSpace = "rail-space"
    /// The list pane's header.
    case listHeader = "list-header"
    /// A list row's selection pill.
    case listSelection = "list-selection"
    /// A list section header's label.
    case listSectionLabel = "list-section-label"
    /// A conversation header's bottom hairline.
    case headerHairline = "header-hairline"
    /// A message's text frame.
    case messageText = "message-text"
    /// The hover bar.
    case hoverBar = "hover-bar"
    /// One cell of the hover bar.
    case hoverCell = "hover-cell"
    /// A reaction pill.
    case reactionPill = "reaction-pill"
    /// The replies bar (the thread summary).
    case repliesBar = "replies-bar"
    /// The inline date divider.
    case dateDivider = "date-divider"
    /// The New line.
    case newLine = "new-line"
    /// The composer.
    case composer
    /// The composer's Send.
    case composerSend = "composer-send"
    /// The typing strip.
    case typingStrip = "typing-strip"
    /// The right card (the thread card, the profile in its slot).
    case rightCard = "right-card"
    /// The search results card.
    case searchResults = "search-results"

    /// The identifier word prefix through which a view names its part.
    package static let identifierPrefix = "fabric.part."

    /// The identifier word a view sets to name this part.
    package var identifier: String { Self.identifierPrefix + rawValue }

    /// The part an identifier names, or `nil` when it names none.
    package init?(identifier: String) {
        guard let word = identifier.split(separator: " ").first(where: { $0.hasPrefix(Self.identifierPrefix) }) else {
            return nil
        }
        self.init(rawValue: String(word.dropFirst(Self.identifierPrefix.utf8.count)))
    }
}

extension SidecarView {
    /// The geometry part the view names through its identifier, if any.
    package var part: GeometryPart? {
        identifier.flatMap(GeometryPart.init(identifier:))
    }
}

/// The three kinds of DESIGN.md 5.5's region table.
package enum DesignRegionKind: String, Sendable, Equatable {
    /// Glass may sit here.
    case host
    /// Never glass.
    case content
    /// Retired with the Messages look: no view may name it.
    case retired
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
    /// The name of its tint when the tint is a named colour (AppKit's catalog name, `labelColor`, or a Fabric role), so
    /// `ColourAudit` judges the role the view asked for rather than the first role with an equal value.
    package let colourRole: String?

    /// A symbol record from its parts.
    package init(name: String, exists: SymbolPresence, frame: DesignRect, colour: SRGBColour?, colourRole: String? = nil) {
        self.name = name
        self.exists = exists
        self.frame = frame
        self.colour = colour
        self.colourRole = colourRole
    }
}

/// Whether a symbol exists on this Mac.
package enum SymbolPresence: String, Sendable, Equatable {
    /// The system has the symbol.
    case present
    /// The system has no symbol of that name.
    case missing
}

/// One text a render draws outside the views' text runs: hosted SwiftUI's, as its accessibility element gives it (a
/// `Text`'s string, a button's or a heading's label, a container's label, role `AXGroup`), or an empty field's
/// placeholder (role `placeholder`).
package struct SidecarDrawnText: Sendable, Equatable {
    /// The text.
    package let text: String
    /// The element's role (`AXStaticText`, `AXButton`, `AXHeading`), or `placeholder`.
    package let role: String
    /// Where it is drawn, in window points from the top left.
    package let frame: DesignRect

    /// A text from its parts.
    package init(text: String, role: String, frame: DesignRect) {
        self.text = text
        self.role = role
        self.frame = frame
    }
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
