package import AppKit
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
    /// What it draws: "photo", "generated" (a person without a photo), "monogram" (a conversation's letters) or
    /// "not-known" (a person not read yet, the neutral tile).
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

    /// A view on the walk, with the label of the list it is in and of the nearest labelled view above it.
    private struct Visit {
        /// The view.
        let view: NSView
        /// The accessibility label of the nearest table or outline above it, empty when none.
        let table: String
        /// The label of the nearest labelled view above it, empty when none.
        let place: String
    }

    /// The pictures `windows` draw now; without `colour`, each without its colour (no render: a recording's tick reads
    /// only whose each picture is and what it draws).
    static func pictures(in windows: [NSWindow], colour withColour: Bool = true) -> [[String: Any]] {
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
                    found.append(entry(of: state, from: visit, in: window, colour: withColour))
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

    /// One picture's JSON object, with its colour when `withColour`.
    private static func entry(of state: SuitePictureState, from visit: Visit, in window: NSWindow, colour withColour: Bool) -> [String: Any] {
        /// The picture's frame in its window.
        let frame = state.view.convert(state.view.bounds, to: nil)
        return [
            "owner": state.owner, "kind": state.kind, "source": String(describing: type(of: visit.view)),
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 },
            "window": window.windowNumber, "table": visit.table, "place": visit.place,
            "colour": (withColour ? colour(of: state.view) : nil) ?? NSNull(),
        ]
    }

    /// How `view` looks now, from a render of it in the app (the `look` read): its size, a digest of the render (two reads
    /// of an unchanged view give one digest) and the mean sRGB colour of its pixels, so a row can tell that a hover
    /// changed a control's look; nil when the view has no size or cannot be drawn.
    static func look(of view: NSView) -> [String: Any]? {
        // No closure in this body: emit-module names nothing bound here (the crash of 2026-11-17 on `look(of:)`).
        guard let rep = render(view) else {
            return nil
        }
        return look(ofRender: rep, size: view.bounds.size)
    }

    /// The look of `rep`, a render of a view `size` points large. Its own method, so no local bound by a pattern is named
    /// from inside a body the module's interface skips (Swift 6.4's emit-module crashed on `look(of:)` written that
    /// way, "Querying VarDecl's type before type-checking parent stmt").
    private static func look(ofRender rep: NSBitmapImageRep, size: CGSize) -> [String: Any]? {
        /// The render as PNG bytes, which the digest is taken of.
        let png: Data = rep.representation(using: .png, properties: [:]) ?? Data()
        if png.isEmpty {
            return nil
        }
        /// The FNV-1a digest of the render's PNG bytes.
        var digest: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in png {
            digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        /// The mean colour of the render's pixels.
        let mean: [Double] = meanColour(of: rep)
        return ["size": [Double(size.width), Double(size.height)], "digest": String(digest, radix: 16), "mean": mean]
    }

    /// The sRGB colour of the visible strokes in a text view drawn into a transparent bitmap.
    static func ink(of view: NSView) -> [Double]? {
        guard let rep = render(view) else { return nil }
        let ink = meanColour(of: rep, onlyInk: true)
        return ink.isEmpty ? nil : ink
    }

    /// The mean sRGB colour (red, green, blue, alpha, to three places) of `rep`'s pixels, read on an even grid of at most
    /// `lookSamples` pixels. A transparent text view's ink uses all of its near-opaque pixels.
    private static func meanColour(of rep: NSBitmapImageRep, onlyInk: Bool = false) -> [Double] {
        /// The step between read pixels.
        let step = onlyInk ? 1 : max(1, Int((Double(rep.pixelsWide * rep.pixelsHigh) / Double(lookSamples)).squareRoot().rounded(.up)))
        /// The sums of each component.
        var sums: [Double] = [0, 0, 0, 0]
        /// How many pixels were read.
        var count = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
            for x in stride(from: 0, to: rep.pixelsWide, by: step) {
                /// The pixel's components, when it has a colour.
                let colour: [Double] = components(rep.colorAt(x: x, y: y)) ?? []
                if colour.count == 4, !onlyInk || colour[3] >= 0.9 {
                    for index in 0..<4 {
                        sums[index] += colour[index]
                    }
                    count += 1
                }
            }
        }
        /// The mean, to three places.
        var mean: [Double] = []
        for sum in sums {
            mean.append(((sum / Double(max(1, count))) * 1000).rounded() / 1000)
        }
        return count == 0 && onlyInk ? [] : mean
    }

    /// `view` drawn into the bitmap AppKit makes for caching its display (`bitmapImageRepForCachingDisplay(in:)`, at the
    /// view's own backing scale), with `cacheDisplay(in:to:)`, its layers included, as the design gallery draws views;
    /// nil when the view has no size or no bitmap can be made. Its colours are read through `colorAt` in sRGB, so neither
    /// raw memory nor another framework is needed.
    static func render(_ view: NSView) -> NSBitmapImageRep? {
        guard view.bounds.width >= 1, view.bounds.height >= 1, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// The sRGB colour (red, green, blue, alpha, to three places) at `sample` of a render of `view`, nil when the view
    /// has no size or cannot be drawn.
    static func colour(of view: NSView) -> [Double]? {
        // No closure in this body: emit-module names nothing bound here (the crash of 2026-11-17 on `look(of:)`).
        guard let rep = render(view) else {
            return nil
        }
        return colour(ofRender: rep)
    }

    /// The colour at `sample` of `rep`, to three places; nil when that pixel has none.
    private static func colour(ofRender rep: NSBitmapImageRep) -> [Double]? {
        /// The sampled pixel's column.
        let column = min(rep.pixelsWide - 1, Int(CGFloat(rep.pixelsWide) * sample.x))
        /// The sampled pixel's row, counted from the top.
        let row = min(rep.pixelsHigh - 1, Int(CGFloat(rep.pixelsHigh) * sample.y))
        /// The pixel's components.
        let colour: [Double] = components(rep.colorAt(x: column, y: row)) ?? []
        if colour.count != 4 {
            return nil
        }
        /// The components to three places.
        var rounded: [Double] = []
        for component in colour {
            rounded.append((component * 1000).rounded() / 1000)
        }
        return rounded
    }

    /// The sRGB components (red, green, blue, alpha) of `colour`, nil without one.
    static func components(_ colour: NSColor?) -> [Double]? {
        colour?.usingColorSpace(.sRGB).map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent), Double($0.alphaComponent)] }
    }
}
