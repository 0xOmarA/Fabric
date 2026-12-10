internal import AppKit
package import FabricComponents
internal import FabricPlatform

/// What the in-app driver reads of a rail tile at every tick of a recording (`SuiteSurfaces`): its label and whether it
/// draws itself chosen, as its layers paint it.
extension RailTileButton: SuiteDrawnSurface {
    /// A rail tile.
    package var suiteSurfaceKind: String {
        "tile"
    }

    /// Its label and "chosen" or "plain".
    package var suiteSurfaceState: String {
        "\(accessibilityLabel() ?? "") \(drawsChosen ? "chosen" : "plain")"
    }
}

/// What the in-app driver reads of the list pane's background: the palette it draws in.
extension ListWashView: SuiteDrawnSurface {
    /// The list pane's background.
    package var suiteSurfaceKind: String {
        "wash"
    }

    /// The name of the active sidebar palette.
    package var suiteSurfaceState: String {
        switch sidebarPalette {
        case .workspace: "workspace"
        case .directMessages: "dms"
        case .homePeek: "homePeek"
        }
    }
}

/// What the in-app driver reads of the conversation list's header: the view or space it names.
extension ListHeaderView: SuiteDrawnSurface {
    /// The list shown.
    package var suiteSurfaceKind: String {
        "list"
    }

    /// "header" and the title drawn.
    package var suiteSurfaceState: String {
        "header \(title)"
    }
}

/// What the in-app driver reads of the Mentions list: that it is the list shown, empty or not.
extension MentionsListPane: SuiteDrawnSurface {
    /// The list shown.
    package var suiteSurfaceKind: String {
        "list"
    }

    /// "mentions".
    package var suiteSurfaceState: String {
        "mentions"
    }
}
