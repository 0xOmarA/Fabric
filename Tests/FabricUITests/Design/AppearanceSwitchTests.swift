import AppKit
import FabricUI
import Foundation
import Testing

/// DESIGN.md 3.0 and 2.7.2: colours come only from the roles, resolved at draw time; no colour is cached across an
/// appearance change.
@MainActor
@Suite
struct AppearanceSwitchTests {
    /// `rolesResolveAtDrawTime`: every gallery sheet, built in one appearance in a window that stays open and switched to
    /// the other, holds in every view the layer colours and text colours of the same sheet built in the new appearance.
    @Test(arguments: GallerySheet.allCases, AppearanceChange.allCases)
    func rolesResolveAtDrawTime(sheet: GallerySheet, change: AppearanceChange) throws {
        // Arrange
        let fresh = try GalleryRenderer.productionSidecar(of: sheet, appearance: change.to)

        // Act
        let switched = try GalleryRenderer.sidecar(of: sheet, after: change)
        let stale = AppearanceSwitchDifference.differences(switched: switched, fresh: fresh)

        // Assert
        #expect(switched.cells.map(\.state) == fresh.cells.map(\.state))
        #expect(switched.cells.map(\.views.count) == fresh.cells.map(\.views.count))
        #expect(stale.isEmpty, "\(change), \(stale.count) views keep a colour: \(stale.prefix(6))")
    }
}

/// A view whose colours after an appearance switch differ from the same view built in the new appearance.
struct AppearanceSwitchDifference: CustomStringConvertible {
    /// The cell's state.
    let state: String
    /// The view's class.
    let className: String
    /// Its layer colours and text colours after the switch.
    let switched: [String]
    /// Its colours built fresh.
    let fresh: [String]

    /// One line for a failure message.
    var description: String {
        "\(state) \(className): \(switched) instead of \(fresh)"
    }

    /// The views of `switched` whose colours differ from the view at the same place in `fresh`.
    static func differences(switched: GallerySidecar, fresh: GallerySidecar) -> [AppearanceSwitchDifference] {
        zip(switched.cells, fresh.cells).flatMap { after, built in
            zip(after.views, built.views).compactMap { view, reference in
                let colours = Self.colours(of: view), expected = Self.colours(of: reference)
                return colours == expected ? nil : AppearanceSwitchDifference(state: after.state, className: view.className, switched: colours, fresh: expected)
            }
        }
    }

    /// A view's layer colours, then the colours of its text runs.
    static func colours(of view: GallerySidecar.View) -> [String] {
        view.colours + view.text.map { "text " + $0.colour }
    }
}
