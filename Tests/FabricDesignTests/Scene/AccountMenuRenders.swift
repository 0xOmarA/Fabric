import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// The account tile's menu and the own-profile menu as the production window opens them for two signed-in accounts
/// (C-135: no still showed the selected account, another account's unread mark or the own-profile menu): the rail's
/// tiles are pressed and the window drawn with the menu card open over it, light and dark, as the person sees it
/// (N28M-19: a drawing of a system menu showed the profile menu's header in a disabled item's ink, which the card never
/// uses).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountMenuRenders {

    /// The strongest ink of the words in `row` (window coordinates) of `output`'s picture, its title line past the
    /// picture slot: the least luminance in light, the greatest in dark.
    static func strongestInk(in row: NSRect, of output: RenderOutput, dark: Bool) -> Double {
        let pixels = output.criticPixels
        let scale = Double(pixels.scale)
        let height = Double(output.sidecar.render.size.height)
        let top = height - Double(row.maxY)
        let luminances = (Int(top * scale)..<Int((top + 24) * scale)).flatMap { y in
            (Int((Double(row.minX) + 52) * scale)..<Int((Double(row.maxX) - 24) * scale)).compactMap { x in
                pixels.colour(x: x, y: y)?.relativeLuminance
            }
        }
        return (dark ? luminances.max() : luminances.min()) ?? (dark ? 0 : 1)
    }
}
