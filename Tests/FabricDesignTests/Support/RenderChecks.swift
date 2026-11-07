import AppKit
import CoreGraphics
import FabricTestHarness
import FabricTestScratch
import Foundation

/// What a render's pixels look like as a whole.
struct PixelSummary: CustomStringConvertible {
    /// The number of distinct colours, at 5 bits per channel.
    let distinctColours: Int
    /// The share of pixels that have the most common colour.
    let shareOfMostCommonColour: Double

    /// The summary of `pixels` inside `region` (the whole render by default), sampled at every fourth pixel of every
    /// fourth row: two pixels per point at scale 2, enough for any drawn element of a render.
    init(_ pixels: RenderPixels, in region: DesignRect? = nil) {
        var counts: [Int: Int] = [:]
        var sampled = 0
        let area = region ?? DesignRect(x: 0, y: 0, width: Double(pixels.width / pixels.scale), height: Double(pixels.height / pixels.scale))
        let scale = Double(pixels.scale)
        let top = max(0, Int(area.y * scale))
        let bottom = min(pixels.height, Int(area.maxY * scale))
        let left = max(0, Int(area.x * scale))
        let right = min(pixels.width, Int(area.maxX * scale))
        for y in stride(from: top, to: bottom, by: 4) {
            for x in stride(from: left, to: right, by: 4) {
                guard let colour = pixels.colour(x: x, y: y) else {
                    continue
                }
                let key = (Int(colour.red * 31) << 10) | (Int(colour.green * 31) << 5) | Int(colour.blue * 31)
                counts[key, default: 0] += 1
                sampled += 1
            }
        }
        distinctColours = counts.count
        shareOfMostCommonColour = sampled == 0 ? 1 : Double(counts.values.max() ?? 0) / Double(sampled)
    }

    /// The summary as text.
    var description: String {
        "\(distinctColours) colours, \((shareOfMostCommonColour * 100).rounded())% the most common"
    }
}

/// Where a render of a window differs from an earlier render of the same window: what a state drew that the window
/// did not draw before it, so a check reads the picture rather than the model behind it. Pixels whose colour moved by
/// more than 1/16 in any channel count as changed, every pixel compared; a render that grew or shrank counts the area
/// only one of the two covers as changed.
struct PixelChange: CustomStringConvertible {
    /// The changed pixels.
    let changed: Int
    /// The changed area's bounds, in points from the top left; nil when nothing changed.
    let bounds: DesignRect?

    /// The change from `before` to `after`.
    init(from before: RenderPixels, to after: RenderPixels) {
        var changed = 0
        var top = Int.max
        var left = Int.max
        var bottom = Int.min
        var right = Int.min
        let width = max(before.width, after.width)
        let height = max(before.height, after.height)
        for y in 0..<height {
            for x in 0..<width {
                let old = before.colour(x: x, y: y)
                let new = after.colour(x: x, y: y)
                let differs: Bool =
                    switch (old, new) {
                    case (.some(let old), .some(let new)):
                        abs(old.red - new.red) > 1.0 / 16 || abs(old.green - new.green) > 1.0 / 16 || abs(old.blue - new.blue) > 1.0 / 16
                    case (.none, .none): false
                    default: true
                    }
                if differs {
                    changed += 1
                    top = min(top, y)
                    bottom = max(bottom, y)
                    left = min(left, x)
                    right = max(right, x)
                }
            }
        }
        self.changed = changed
        let scale = Double(max(after.scale, 1))
        bounds =
            changed == 0
            ? nil : DesignRect(x: Double(left) / scale, y: Double(top) / scale, width: Double(right - left + 1) / scale, height: Double(bottom - top + 1) / scale)
    }

    /// The changed pixels inside `region` (points from the top left) of `after`'s frame, counted again from the two
    /// renders.
    static func changed(from before: RenderPixels, to after: RenderPixels, in region: DesignRect) -> Int {
        let scale = Double(max(after.scale, 1))
        var changed = 0
        for y in max(0, Int(region.y * scale))..<max(0, min(after.height, Int(region.maxY * scale))) {
            for x in max(0, Int(region.x * scale))..<max(0, min(after.width, Int(region.maxX * scale))) {
                guard let new = after.colour(x: x, y: y) else {
                    continue
                }
                guard let old = before.colour(x: x, y: y) else {
                    changed += 1
                    continue
                }
                if abs(old.red - new.red) > 1.0 / 16 || abs(old.green - new.green) > 1.0 / 16 || abs(old.blue - new.blue) > 1.0 / 16 {
                    changed += 1
                }
            }
        }
        return changed
    }

    /// The change as text.
    var description: String {
        "\(changed) pixels changed in \(bounds.map { "\($0)" } ?? "nothing")"
    }
}

/// Watches whether any window of this process is on screen: by the window server's list of on-screen windows (which
/// needs no permission and shows no prompt; window names are withheld, owners are not) and by AppKit's own
/// `isVisible`, each time the test looks.
@MainActor
final class ScreenWatch {
    /// The on-screen windows seen, as their numbers.
    private(set) var onScreen: [Int] = []
    /// The visible windows seen, as their titles.
    private(set) var visible: [String] = []
    /// How often the watch looked.
    private(set) var looks = 0

    /// Looks once.
    func look() {
        looks += 1
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        onScreen += listed.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }.compactMap { $0[kCGWindowNumber as String] as? Int }
        visible += NSApplication.shared.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.title)" }
    }
}

/// Where a test's renders go: under `FABRIC_DESIGN_RENDERS` when `scripts/design-renders.sh` set it (the folder the
/// critic reads), else in the test's scratch folder.
enum DesignRenders {
    /// The run folder for renders of `name`.
    static func folder(named name: String) throws -> RenderRunFolder {
        if let root = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !root.isEmpty {
            return RenderRunFolder(url: URL(filePath: root, directoryHint: .isDirectory))
        }
        return RenderRunFolder(url: try TestScratch.newFolder(named: "renders-\(name)"))
    }
}
