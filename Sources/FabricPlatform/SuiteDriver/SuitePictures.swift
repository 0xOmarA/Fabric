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

    /// The pictures `windows` draw now.
    static func pictures(in windows: [NSWindow]) -> [[String: Any]] {
        /// The pictures found, in the windows' order.
        var found: [[String: Any]] = []
        for window in windows {
            guard let content = window.contentView else {
                continue
            }
            /// The views left to visit.
            var pending: [NSView] = [content]
            while let view = pending.popLast() {
                if view.isHidden {
                    continue
                }
                if let drawn = view as? any SuiteDrawnPicture, let state = drawn.suitePicture, !state.view.isHiddenOrHasHiddenAncestor {
                    found.append(entry(of: state, from: view, in: window))
                }
                pending.append(contentsOf: view.subviews)
            }
        }
        return found
    }

    /// One picture's JSON object.
    private static func entry(of state: SuitePictureState, from source: NSView, in window: NSWindow) -> [String: Any] {
        /// The picture's frame in its window.
        let frame = state.view.convert(state.view.bounds, to: nil)
        return [
            "owner": state.owner, "kind": state.kind, "source": String(describing: type(of: source)),
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 },
            "window": window.windowNumber, "table": table(of: state.view), "place": place(of: state.view),
            "colour": colour(of: state.view) ?? NSNull(),
        ]
    }

    /// The accessibility label of the table or outline `view` is in, empty when none.
    static func table(of view: NSView) -> String {
        /// The ancestor being looked at.
        var current = view.superview
        while let ancestor = current {
            if let table = ancestor as? NSTableView {
                return table.accessibilityLabel() ?? ""
            }
            current = ancestor.superview
        }
        return ""
    }

    /// The label of the nearest enclosing view that has one (a row, a card, a pane), empty when none.
    static func place(of view: NSView) -> String {
        /// The ancestor being looked at.
        var current = view.superview
        while let ancestor = current {
            if let label = ancestor.accessibilityLabel(), !label.isEmpty {
                return label
            }
            current = ancestor.superview
        }
        return ""
    }

    /// How `view` looks now, from a render of its layers in the app (the `look` read): its size, a digest of the render's
    /// bytes (two reads of an unchanged view give one digest) and the mean of its pixels' sRGB colours, so a row can
    /// tell that a hover changed a control's look; nil when the view has no layer or no size.
    static func look(of view: NSView) -> [String: Any]? {
        guard let context = render(view) else {
            return nil
        }
        guard let bytes = Self.bytes(of: context) else {
            return nil
        }
        /// The FNV-1a digest of the bytes.
        var digest: UInt64 = 0xcbf2_9ce4_8422_2325
        /// The sums of each component.
        var sums: [Double] = [0, 0, 0, 0]
        for (index, byte) in bytes.enumerated() {
            digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
            sums[index % 4] += Double(byte)
        }
        /// How many pixels were summed.
        let pixels = Double(max(1, bytes.count / 4))
        return [
            "size": [Double(view.bounds.width), Double(view.bounds.height)], "digest": String(digest, radix: 16),
            "mean": sums.map { (($0 / pixels / 255) * 1000).rounded() / 1000 },
        ]
    }

    /// A render of `view`'s layers at two pixels a point, its rows from the top, in sRGB; nil when the view has no layer
    /// or no size.
    static func render(_ view: NSView) -> CGContext? {
        guard let layer = view.layer, view.bounds.width >= 1, view.bounds.height >= 1 else {
            return nil
        }
        /// The render's scale: two pixels a point, as on the Mac's screen.
        let scale: CGFloat = 2
        /// The render's width in pixels.
        let width = Int(ceil(view.bounds.width * scale))
        /// The render's height in pixels.
        let height = Int(ceil(view.bounds.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return nil
        }
        context.scaleBy(x: scale, y: scale)
        if !layer.isGeometryFlipped && !view.isFlipped {
            // The layer's origin is its bottom: draw it so the context's rows run from the top, as the sample reads them.
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        return context
    }

    /// A render's bytes, row after row from the top, four a pixel (red, green, blue, alpha), read through an image of the
    /// render rather than its raw memory; nil when no image can be made of it.
    static func bytes(of context: CGContext) -> Data? {
        context.makeImage()?.dataProvider?.data.map { $0 as Data }
    }

    /// The sRGB colour (red, green, blue, alpha, to three places) at `sample` of a render of `view`'s layers, nil when the
    /// view has no layer or no size.
    static func colour(of view: NSView) -> [Double]? {
        guard let context = render(view) else {
            return nil
        }
        /// The render's width in pixels.
        let width = context.width
        /// The render's height in pixels.
        let height = context.height
        guard let bytes = Self.bytes(of: context) else {
            return nil
        }
        /// The sampled pixel's column.
        let column = min(width - 1, Int(CGFloat(width) * sample.x))
        /// The sampled pixel's row, counted from the top.
        let row = min(height - 1, Int(CGFloat(height) * sample.y))
        /// Where the pixel's four bytes start.
        let start = bytes.startIndex + row * context.bytesPerRow + column * 4
        /// The pixel's bytes: red, green, blue and alpha.
        let pixel = Array(bytes[start..<start + 4])
        /// The pixel's alpha, which the colour components are premultiplied by.
        let alpha = Double(pixel[3]) / 255
        guard alpha > 0 else {
            return [0, 0, 0, 0]
        }
        return [Double(pixel[0]) / 255 / alpha, Double(pixel[1]) / 255 / alpha, Double(pixel[2]) / 255 / alpha, alpha].map {
            (min($0, 1) * 1000).rounded() / 1000
        }
    }
}
