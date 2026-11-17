package import AppKit
internal import Foundation

/// The in-app driver's `drawn` read: what a view draws, from its layers and properties, never from pixels (no picture of
/// the screen is taken). A row tells from it whether a control draws a state its accessibility value claims, such as
/// the rail's chosen tile (its fill) against its radio button's value.
///
/// The view is the element's own when the element is a view, or the control of a cell. Colours are sRGB components
/// (red, green, blue, alpha, each 0 to 1, rounded to three places), null when the layer has none; frames are in the
/// view's layer coordinates.
@MainActor
package enum SuiteDrawnState {
    /// The JSON object of what `object`'s view draws, nil when no view draws it: the object itself when it is a view,
    /// else the control among `windows`' views whose cell it is (a cell's own `controlView` is an unowned reference the
    /// strict memory checks refuse).
    package static func read(_ object: NSObject, in windows: [NSWindow]) -> [String: Any]? {
        guard let view = (object as? NSView) ?? control(holding: object, in: windows) else {
            return nil
        }
        var line: [String: Any] = [
            "class": String(describing: type(of: view)), "bounds": [Double(view.bounds.width), Double(view.bounds.height)], "hidden": view.isHiddenOrHasHiddenAncestor,
            "background": colour(view.layer?.backgroundColor),
        ]
        if let image = (view as? NSButton)?.image ?? (view as? NSImageView)?.image {
            line["image"] = [Double(image.size.width), Double(image.size.height)]
        }
        line["sublayers"] = (view.layer?.sublayers ?? []).map(Self.describe)
        return line
    }

    /// The control whose cell is `cell`, searched from the content views of `windows` down.
    static func control(holding cell: NSObject, in windows: [NSWindow]) -> NSControl? {
        var pending: [NSView] = windows.compactMap(\.contentView)
        while let view = pending.popLast() {
            if let control = view as? NSControl, control.cell === cell {
                return control
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// One sublayer: class, frame, hidden, background, and a shape layer's fill, stroke and path box.
    static func describe(_ layer: CALayer) -> [String: Any] {
        var entry: [String: Any] = [
            "class": String(describing: type(of: layer)),
            "frame": [layer.frame.minX, layer.frame.minY, layer.frame.width, layer.frame.height].map(Double.init),
            "hidden": layer.isHidden, "background": colour(layer.backgroundColor),
        ]
        if let shape = layer as? CAShapeLayer {
            entry["fill"] = colour(shape.fillColor)
            entry["stroke"] = colour(shape.strokeColor)
            if let path = shape.path {
                let box = path.boundingBox
                entry["path"] = [box.minX, box.minY, box.width, box.height].map(Double.init)
            } else {
                entry["path"] = NSNull()
            }
        }
        return entry
    }

    /// `value` as rounded sRGB components, or null.
    static func colour(_ value: CGColor?) -> Any {
        components(of: value).map { $0 as Any } ?? NSNull()
    }

    /// The rounded sRGB components of `value`, nil without a colour.
    static func components(of value: CGColor?) -> [Double]? {
        value.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }.map { srgb in
            [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent].map { (Double($0) * 1000).rounded() / 1000 }
        }
    }
}
