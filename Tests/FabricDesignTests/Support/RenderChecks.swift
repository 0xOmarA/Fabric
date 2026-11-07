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
