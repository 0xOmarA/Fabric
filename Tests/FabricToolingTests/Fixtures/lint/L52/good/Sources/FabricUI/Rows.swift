internal import AppKit
internal import FabricComponents
internal import SwiftUI

// A subclass of a listed type is a view type too: it is listed as that type's part.
final class SidebarPlate: Plate {}

/// A pane composition.
struct SettingsPane: View, Equatable {
    var body: some View { Text("Settings") }
}

/// Not a view: a struct conforming to other protocols.
struct RowMetrics: Equatable {}
