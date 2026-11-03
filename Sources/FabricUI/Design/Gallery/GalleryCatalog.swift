package import AppKit
internal import SwiftUI

/// The sheets of the component gallery (DESIGN.md 5.3 set A): one per component of W14.16's share of section 2.11 and
/// one per token family. The raw value is the sheet's file stem.
nonisolated package enum GallerySheet: String, CaseIterable, Sendable {
    /// C28: every size, the eight hues, an emoji, the fallback figure, presence and badges, right to left.
    case avatars = "C28-avatars"
    /// C28: the member stack, the count tile and the facepile.
    case avatarGroups = "C28-avatar-groups"
    /// C29: every mark on every surface it sits on.
    case marks = "C29-marks"
    /// C30: the field and a card in each state.
    case fieldAndCards = "C30-field-and-cards"
    /// C37: each banner kind, with and without a close button, wide and narrow.
    case banners = "C37-banners"
    /// C38: the card, list and full-page states and skeletons.
    case states = "C38-states"
    /// C47: both local notices.
    case localNotices = "C47-local-notices"
    /// C67: buttons, the sheet header, sheet tabs and content cards.
    case sheets = "C67-sheets"
    /// C69: the Preferences rows.
    case preferencesRows = "C69-preferences-rows"
    /// C70: each toast, glass and opaque.
    case toasts = "C70-toasts"
    /// The inline error line alone, with Try Again beside it and under it.
    case inlineErrorLine = "inline-error-line"
    /// 2.2: every text role.
    case typography = "tokens-typography"
    /// 2.6: every colour role as a swatch.
    case colours = "tokens-colours"
    /// 2.8: every symbol.
    case symbols = "tokens-symbols"
}

/// One cell of a gallery sheet: the state's name and the view that draws it.
@MainActor
package struct GalleryCell {
    /// The state's name, unique within its sheet.
    package let state: String
    /// The view drawing the state.
    package let view: NSView
    /// The surface the cell sits on.
    package let background: GalleryBackground
}

/// What a cell's component sits on (the surfaces of 2.6).
nonisolated package enum GalleryBackground: Sendable, Hashable, CaseIterable {
    /// A card: `cardBackground`.
    case card
    /// The list pane: the wash over the field, at the pane's middle.
    case listPane
    /// A hovered row on the pane: `listHover` over the pane.
    case listHover
    /// The selected pill on the pane.
    case listSelected
    /// The selected pill while the window is not key.
    case listSelectedInactive
    /// The field, at the rail's middle.
    case field
}

extension GalleryBackground {
    /// The colour the cell's background is filled with in `appearance`, by `FieldPainter` for the field and the pane.
    @MainActor
    package func colour(in appearance: DesignAppearance) -> SRGBValue {
        let painter = FieldPainter(theme: .current, size: FieldPainter.referenceSize, conditions: FieldConditions(appearance: appearance))
        let pane = ReferenceGeometry.listPane
        let paneMiddle = painter.paneColour(at: CGPoint(x: pane.midX, y: pane.midY), paneTop: pane.minY, paneHeight: pane.height)
        switch self {
        case .card: return FabricColor.resolved(.cardBackground, in: appearance)
        case .listPane: return paneMiddle
        case .listHover: return FabricColor.resolved(.listHover, in: appearance).over(paneMiddle)
        case .listSelected: return FabricColor.resolved(.listSelected, in: appearance).over(paneMiddle)
        case .listSelectedInactive: return FabricColor.resolved(.listSelectedInactive, in: appearance).over(paneMiddle)
        case .field: return painter.colour(at: CGPoint(x: 36, y: 450))
        }
    }

    /// The 1 pt edge drawn inside the background in `appearance`: the selected pill's `listSelectedEdge` where it
    /// draws (Increase Contrast); nothing elsewhere.
    @MainActor
    package func edge(in appearance: DesignAppearance) -> SRGBValue? {
        guard self == .listSelected, FabricTheme.current.colour(.listSelectedEdge).value(in: appearance) != nil else {
            return nil
        }
        return FabricColor.resolved(ThemeColourRole.listSelectedEdge, in: appearance)
    }

    /// The avatar and mark surface of the background.
    package var avatarSurface: AvatarSurface {
        switch self {
        case .card: .card
        case .listPane, .listHover: .listPane
        case .listSelected: .listSelected
        case .listSelectedInactive: .listSelectedInactive
        case .field: .field
        }
    }
}

/// The component gallery (DESIGN.md 4.3 W14.16, 5.3 set A): every component of W14.16 in every state, built from the
/// production components with 5.2's fictional cast only, for the render matrix and the critic.
///
/// ```swift
/// let cells = ComponentGallery.cells(of: .marks, appearance: .dark, options: .standard)
/// ```
@MainActor
package enum ComponentGallery {
    /// The cells of `sheet` drawn in `appearance` with `options`.
    package static func cells(of sheet: GallerySheet, appearance: DesignAppearance, options: DisplayOptions) -> [GalleryCell] {
        switch sheet {
        case .avatars: GallerySamples.avatarCells(options: options)
        case .avatarGroups: GallerySamples.avatarGroupCells(options: options)
        case .marks: GallerySamples.markCells(options: options)
        case .fieldAndCards: GallerySamples.fieldCells(options: options)
        case .banners: GallerySamples.bannerCells(appearance: appearance, options: options)
        case .states: GallerySamples.stateCells(appearance: appearance, options: options)
        case .localNotices: GallerySamples.noticeCells(appearance: appearance, options: options)
        case .sheets: GallerySamples.sheetCells(appearance: appearance, options: options)
        case .preferencesRows: GallerySamples.preferencesCells(options: options)
        case .toasts: GallerySamples.toastCells(appearance: appearance)
        case .inlineErrorLine: GallerySamples.inlineErrorCells(appearance: appearance)
        case .typography: GallerySamples.typographyCells(appearance: appearance)
        case .colours: GallerySamples.colourCells(appearance: appearance)
        case .symbols: GallerySamples.symbolCells(appearance: appearance)
        }
    }

    /// Every state a sheet must show, from the enumerations and tables that define the component's states; the
    /// gallery tests check each is drawn.
    package static func requiredStates(of sheet: GallerySheet) -> [String] {
        switch sheet {
        case .avatars: GallerySamples.avatarStates
        case .avatarGroups: GallerySamples.avatarGroupStates
        case .marks: GallerySamples.markStates
        case .fieldAndCards: GallerySamples.fieldStates
        case .banners: GallerySamples.bannerStates
        case .states: GallerySamples.stateStates
        case .localNotices: LocalNoticeKind.allCases.map { "\($0)" }
        case .sheets: GallerySamples.sheetStates
        case .preferencesRows: GallerySamples.preferencesStates
        case .toasts: GallerySamples.toastStates
        case .inlineErrorLine: ["alone", "retry-beside", "retry-under"]
        case .typography: GallerySamples.typographyStates
        case .colours: ColourRole.allCases.map(\.rawValue) + ThemeColourRole.allCases.map(\.rawValue)
        case .symbols: SymbolName.allCases.map(\.rawValue)
        }
    }

    /// The sheets a component reacts to Reduce Transparency or the inactive window in, which the gallery renders with
    /// those states as cells of their own (the field, the cards, the toasts and the selected-row marks).
    package static let sheetsWithTransparencyAndKeyStates: Set<GallerySheet> = [.fieldAndCards, .toasts, .marks]
}
