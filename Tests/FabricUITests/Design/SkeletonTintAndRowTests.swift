import AppKit
import FabricComponents
import FabricCore
import FabricTestViews
import FabricUI
import Foundation
import SwiftUI
import Testing

@MainActor
@Suite
struct SkeletonTintAndRowTests {
    /// 3.5.10 and 3.31.2: while the space hierarchy loads, the rail shows two skeleton space tiles as the single rail
    /// column draws its space tiles (D8): 32 pt on the 44 pt space pitch at radius 8, drawn with continuous corners, the
    /// same side, spacing and radius as the drawn tiles.
    @Test func railSkeletonIsTwoSpaceTilesAtTheTilesRadius() throws {
        let shapes = SkeletonView.railTiles
        let drawnPitch = RailSpaceLayout.tileTop(at: 1) - RailSpaceLayout.tileTop(at: 0)
        let drawnRadius = RailTileButton.radius(of: .space(try RoomId("!space:example.org")))

        let view = SkeletonView(shapes: shapes, surface: .field, label: "Loading", frame: CGRect(x: 0, y: 0, width: 36, height: 80))

        #expect(shapes.map(\.frame) == [CGRect(x: 0, y: 0, width: 36, height: 36), CGRect(x: 0, y: 44, width: 36, height: 36)])
        #expect(shapes.map(\.frame.width) == [FabricMetric[.railSpaceTile], FabricMetric[.railSpaceTile]])
        #expect(shapes[1].frame.minY - shapes[0].frame.minY == drawnPitch)
        #expect(view.shapeLayers.map(\.cornerRadius) == [drawnRadius, drawnRadius] && drawnRadius == 8)
        #expect(view.shapeLayers.allSatisfy { $0.cornerCurve == .continuous })
    }

    /// C69: a dependent checkbox row is indented 24 pt under its parent (Slack's nested option, `preferences/045`) and,
    /// while the parent is off, cannot change and
    /// draws its title and help in the system's disabled ink; with the parent on, or at the top level, it is enabled
    /// in `bodyText` and `metaText`.
    @Test func dependentCheckboxIsIndentedAndDisabledWhileItsParentIsOff() {
        let off = PrefsCheckboxRow("Include the sender's name", isOn: .constant(false), placement: .dependent(parent: .off))
        let on = PrefsCheckboxRow("Include the sender's name", isOn: .constant(true), placement: .dependent(parent: .on))
        let top = PrefsCheckboxRow("Show a preview of the message", isOn: .constant(true))

        let indents = [off.indent, on.indent, top.indent]
        let allowed = [off.placementAllowsChanges, on.placementAllowsChanges, top.placementAllowsChanges]

        #expect(indents == [24, 24, 0])
        #expect(allowed == [false, true, true])
        #expect(PrefsCheckboxRow.titleColour(enabled: false) == .fixed(.disabledGlyph) && PrefsCheckboxRow.helpColour(enabled: false) == .fixed(.disabledGlyph))
        #expect(PrefsCheckboxRow.titleColour(enabled: true) == .fixed(.bodyText) && PrefsCheckboxRow.helpColour(enabled: true) == .fixed(.metaText))
    }
}
