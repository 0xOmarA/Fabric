/// The window facts used by the render assertions. IDs are indices into the preorder view list.
struct RenderSidecar: Sendable {
    let render: RenderKey
    let displayOptions: DesignDisplayOptions
    let transcriptTextSize: Double
    var views: [SidecarView]
    let drawnText: [SidecarDrawnText]

    func nearestRegion(of view: SidecarView) -> SidecarView? {
        ([view] + ancestors(of: view)).first { $0.region != nil }
    }

    func view(_ id: Int) -> SidecarView? {
        views.indices.contains(id) && views[id].id == id ? views[id] : views.first { $0.id == id }
    }

    func ancestors(of view: SidecarView) -> [SidecarView] {
        var chain: [SidecarView] = []
        var next = view.parent
        while let id = next, let parent = self.view(id), !chain.contains(where: { $0.id == id }) {
            chain.append(parent)
            next = parent.parent
        }
        return chain
    }
}

struct SidecarView: Sendable {
    let id: Int
    let parent: Int?
    let className: String
    let isSystem: Bool
    let identifier: String?
    let region: DesignRegion?
    let frame: DesignRect
    let visibility: ViewVisibility
    let alpha: Double
    let glass: GlassKind
    let colours: [SidecarColour]
    var textRuns: [SidecarTextRun]
    let symbols: [SidecarSymbol]
    let accessibilityLabel: String?
    let control: ControlState
    let glassContainer: Int?
    let straySubviews: Int
    let hasBorder: Bool
    let row: RowSelection
}

enum RowSelection: String, Sendable, Equatable {
    case notARow = "none"
    case unselected
    case selected
}

enum ControlState: String, Sendable, Equatable {
    case notAControl = "none"
    case enabled
    case disabled
}

enum ViewVisibility: String, Sendable, Equatable {
    case shown
    case hidden
    case hiddenByAncestor = "hidden-by-ancestor"
}

enum GlassKind: Sendable, Equatable {
    case notGlass
    case effectView
    case container
    case bezel
}

enum DesignRegion: String, Sendable, Equatable, CaseIterable {
    case toolbar
    case headerCapsules = "header-capsules"
    case sideCardHeader = "side-card-header"
    case floatingControls = "floating-controls"
    case bottomAccessory = "bottom-accessory"
    case editedRowEditor = "edited-row-editor"
    case listCapsuleHost = "list-capsule-host"
    case callCapsule = "call-capsule"
    case callControls = "call-controls"
    case callAudioControls = "call-audio-controls"
    case callEndedActions = "call-ended-actions"
    case ringMirror = "ring-mirror"
    case photoGridControls = "photo-grid-controls"
    case mediaViewerControls = "media-viewer-controls"
    case mediaViewerPaging = "media-viewer-paging"
    case mediaViewerZoom = "media-viewer-zoom"
    case mediaViewerRetry = "media-viewer-retry"
    case field
    case rail
    case listPane = "list-pane"
    case card
    case cardDocument = "card-document"
    case tableRow = "table-row"
    case conversationHeader = "conversation-header"
    case sheetContent = "sheet-content"
    case settingsWindow = "settings-window"
    case settingsExample = "settings-example"
    case composerContainer = "composer-container"
    case editFieldGroup = "edit-field-group"
    case floatingButtonHost = "floating-button-host"
    case detailsTopBar = "details-top-bar"
    case detailsTabs = "details-tabs"
    case photosBottomBar = "photos-bottom-bar"
    case tapbackPickerPanel = "tapback-picker-panel"
    case inviteBar = "invite-bar"
    case newMessageCapsule = "new-message-capsule"
    case transcriptDocument = "transcript-document"

    static let identifierPrefix = "fabric.design."

    var kind: DesignRegionKind {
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

    var identifier: String { Self.identifierPrefix + rawValue }

    init?(identifier: String) {
        guard let word = identifier.split(separator: " ").first(where: { $0.hasPrefix(Self.identifierPrefix) }) else {
            return nil
        }
        self.init(rawValue: String(word.dropFirst(Self.identifierPrefix.utf8.count)))
    }
}

enum GeometryPart: String, Sendable {
    case railSpace = "rail-space"
    case hoverBar = "hover-bar"
    case hoverCell = "hover-cell"
    case repliesBar = "replies-bar"
    case composer
    case rightCard = "right-card"

    static let identifierPrefix = "fabric.part."

    var identifier: String { Self.identifierPrefix + rawValue }

    init?(identifier: String) {
        guard let word = identifier.split(separator: " ").first(where: { $0.hasPrefix(Self.identifierPrefix) }) else {
            return nil
        }
        self.init(rawValue: String(word.dropFirst(Self.identifierPrefix.utf8.count)))
    }
}

extension SidecarView {
    var part: GeometryPart? {
        identifier.flatMap(GeometryPart.init(identifier:))
    }
}

enum DesignRegionKind: String, Sendable, Equatable {
    case host
    case content
    case retired
}

struct SidecarColour: Sendable, Equatable {
    let slot: ColourSlot
    let colour: SRGBColour
    let role: String?
    let source: ColourSource
}

enum ColourSlot: String, Sendable, Equatable {
    case background
    case border
    case fill
    case tint
    case shadow
}

enum ColourSource: String, Sendable, Equatable {
    case colour
    case image
}

struct SidecarTextRun: Sendable, Equatable {
    let text: String
    let font: String
    let size: Double
    let weight: Double
    var ink: TextInk
    let colourRole: String?
    let frame: DesignRect

    init(text: String, font: String, size: Double, weight: Double, ink: TextInk, colourRole: String?, frame: DesignRect) {
        self.text = text
        self.font = font
        self.size = hundredths(size)
        self.weight = hundredths(weight)
        self.ink = ink
        self.colourRole = colourRole
        self.frame = frame
    }

    var isLarge: Bool {
        size >= 18 || (size >= 14 && weight >= 0.4)
    }
}

enum TextInk: Sendable, Equatable {
    case declared(SRGBColour)
    case context

    var declared: SRGBColour? {
        if case .declared(let colour) = self { colour } else { nil }
    }
}

struct SidecarSymbol: Sendable {
    let name: String
    let frame: DesignRect
    let colour: SRGBColour?
}

struct SidecarDrawnText: Sendable {
    let text: String
    let role: String
    let frame: DesignRect
}
