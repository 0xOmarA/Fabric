package import AppKit
internal import CoreImage
internal import Foundation

/// A view that draws a person's or a conversation's picture, which the in-app driver reads as drawn (`pictures`).
@MainActor
package protocol SuiteDrawnPicture: NSView {
    /// What the picture is now; nil while it shows nothing.
    var suitePicture: SuitePictureState? { get }
}

/// One picture as the driver reads it.
@MainActor
package struct SuitePictureState {
    /// Whose picture it is: the user ID of a person's generated picture, the room ID of a conversation's monogram, empty
    /// for a photo (a photo names nobody).
    package let owner: String
    /// What it draws: "photo", "generated" (a person without a photo) or "monogram" (a conversation's letters).
    package let kind: String
    /// The view whose layer draws it, rendered for the read.
    package let view: NSView

    /// A state from its parts.
    package init(owner: String, kind: String, view: NSView) {
        self.owner = owner
        self.kind = kind
        self.view = view
    }
}

/// The driver's `pictures` read: every picture the windows draw now, one JSON object each: its owner and kind, the class
/// of the view that shows it (`source`: an avatar, a profile card's body), its frame
/// in its window, its window, where it sits (`table`, the accessibility label of the list it is in, such as "Messages"
/// or a sidebar's; `place`, the nearest enclosing element's label), and its colour, sampled from a render of the
/// picture's own layers in the app (no picture of the screen is taken) at one point of its square, the same point in
/// every picture, so two pictures of one person in two places can be compared (the owner's report of 2026-11-17: one
/// person's generated picture had one colour in the sidebar and another in the conversation).
@MainActor
package enum SuitePictures {
    /// Where in the square the colour is read, as fractions of its width and height from its top leading corner: above
    /// the figure of a generated picture, inside the rounded corners.
    static let sample = CGPoint(x: 0.5, y: 0.12)
    /// The most pixels a look reads for its mean colour; a larger view is read on an even grid.
    static let lookSamples = 4_096
    /// The Core Image context blank bitmaps come from: one, on the CPU, without colour management (a clear image needs
    /// none), as the design gallery makes its bitmaps without raw pointers.
    private static let blankContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .useSoftwareRenderer: true])

    /// A view on the walk, with the label of the list it is in and of the nearest labelled view above it.
    private struct Visit {
        /// The view.
        let view: NSView
        /// The accessibility label of the nearest table or outline above it, empty when none.
        let table: String
        /// The label of the nearest labelled view above it, empty when none.
        let place: String
    }

    /// The pictures `windows` draw now.
    static func pictures(in windows: [NSWindow]) -> [[String: Any]] {
        /// The pictures found, in the windows' order.
        var found: [[String: Any]] = []
        for window in windows {
            guard let content = window.contentView else {
                continue
            }
            /// The views left to visit, each with what lies above it (read on the way down, never through `superview`).
            var pending: [Visit] = [Visit(view: content, table: "", place: "")]
            while let visit = pending.popLast() {
                if visit.view.isHidden {
                    continue
                }
                if let drawn = visit.view as? any SuiteDrawnPicture, let state = drawn.suitePicture, !state.view.isHiddenOrHasHiddenAncestor {
                    found.append(entry(of: state, from: visit, in: window))
                }
                /// The list the view's subviews are in.
                let table = (visit.view as? NSTableView).map { $0.accessibilityLabel() ?? "" } ?? visit.table
                /// The nearest labelled view above the subviews.
                let place = visit.view.accessibilityLabel().flatMap { $0.isEmpty ? nil : $0 } ?? visit.place
                for subview in visit.view.subviews {
                    pending.append(Visit(view: subview, table: table, place: place))
                }
            }
        }
        return found
    }

    /// One picture's JSON object.
    private static func entry(of state: SuitePictureState, from visit: Visit, in window: NSWindow) -> [String: Any] {
        /// The picture's frame in its window.
        let frame = state.view.convert(state.view.bounds, to: nil)
        return [
            "owner": state.owner, "kind": state.kind, "source": String(describing: type(of: visit.view)),
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 },
            "window": window.windowNumber, "table": visit.table, "place": visit.place,
            "colour": colour(of: state.view) ?? NSNull(),
        ]
    }

    /// How `view` looks now, from a render of it in the app (the `look` read): its size, a digest of the render (two reads
    /// of an unchanged view give one digest) and the mean sRGB colour of its pixels, so a row can tell that a hover
    /// changed a control's look; nil when the view has no size or cannot be drawn.
    static func look(of view: NSView) -> [String: Any]? {
        guard let rep = render(view), let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        /// The FNV-1a digest of the render's PNG bytes.
        var digest: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in png {
            digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        /// The step between read pixels, so at most `lookSamples` are read.
        let step = max(1, Int((Double(rep.pixelsWide * rep.pixelsHigh) / Double(lookSamples)).squareRoot().rounded(.up)))
        /// The sums of each component.
        var sums: [Double] = [0, 0, 0, 0]
        /// How many pixels were read.
        var count = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
            for x in stride(from: 0, to: rep.pixelsWide, by: step) {
                guard let colour = components(rep.colorAt(x: x, y: y)) else {
                    continue
                }
                for index in 0..<4 {
                    sums[index] += colour[index]
                }
                count += 1
            }
        }
        /// The number of pixels the sums are divided by.
        let pixels = Double(max(1, count))
        return [
            "size": [Double(view.bounds.width), Double(view.bounds.height)], "digest": String(digest, radix: 16),
            "mean": sums.map { (($0 / pixels) * 1000).rounded() / 1000 },
        ]
    }

    /// `view` drawn into a bitmap at two pixels a point in sRGB (`cacheDisplay(in:to:)`, its layers included, as the
    /// design gallery draws views); nil when the view has no size or no bitmap can be made.
    static func render(_ view: NSView) -> NSBitmapImageRep? {
        guard view.bounds.width >= 1, view.bounds.height >= 1, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        /// A clear image of the bitmap's size in pixels.
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: ceil(view.bounds.width * 2), height: ceil(view.bounds.height * 2)))
        guard let pixels = blankContext.createCGImage(clear, from: clear.extent, format: .RGBA8, colorSpace: srgb) else {
            return nil
        }
        /// The bitmap drawn into.
        let rep = NSBitmapImageRep(cgImage: pixels)
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// The sRGB colour (red, green, blue, alpha, to three places) at `sample` of a render of `view`, nil when the view
    /// has no size or cannot be drawn.
    static func colour(of view: NSView) -> [Double]? {
        guard let rep = render(view) else {
            return nil
        }
        /// The sampled pixel's column.
        let column = min(rep.pixelsWide - 1, Int(CGFloat(rep.pixelsWide) * sample.x))
        /// The sampled pixel's row, counted from the top.
        let row = min(rep.pixelsHigh - 1, Int(CGFloat(rep.pixelsHigh) * sample.y))
        return components(rep.colorAt(x: column, y: row)).map { colour in colour.map { ($0 * 1000).rounded() / 1000 } }
    }

    /// The sRGB components (red, green, blue, alpha) of `colour`, nil without one.
    static func components(_ colour: NSColor?) -> [Double]? {
        colour?.usingColorSpace(.sRGB).map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent), Double($0.alphaComponent)] }
    }
}
