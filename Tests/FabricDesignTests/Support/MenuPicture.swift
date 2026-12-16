import AppKit
import FabricTestViews
import Foundation
import ImageIO

/// A drawing of an `NSMenu` as macOS 26 draws it open, for a render to show what a menu holds beside the window it opens
/// from: an open menu is the system's own window and cannot be rendered offscreen (DESIGN.md 5.4), so this draws the
/// menu's items (symbols and images, titles and attributed titles with their tab stops, subtitles, key equivalents,
/// submenu chevrons, separators, disabled rows in the tertiary ink, one highlighted row, an on item's checkmark in a
/// column of its own, each line of a subtitle and an item's badge at the trailing edge) on the system menu's rounded
/// panel. It shows contents, order and row anatomy, not the system's material.
@MainActor
final class MenuPicture: NSView {
    /// The left inset of a row's image.
    static let imageInset: CGFloat = 12
    /// Where titles start when any row has an image.
    static let titleInset: CGFloat = 38
    /// A row's height without a subtitle.
    static let rowHeight: CGFloat = 24
    /// A row's height with a subtitle line under its title.
    static let subtitledHeight: CGFloat = 40
    /// A separator's height, its hairline in the middle.
    static let separatorHeight: CGFloat = 11
    /// The panel's padding above the first row and below the last.
    static let padding: CGFloat = 5
    /// The panel's corner radius.
    static let radius: CGFloat = 10
    /// The checkmark column's width, before images and titles, while any item is on.
    static let stateColumn: CGFloat = 14
    /// A subtitle line's height.
    static let subtitleLine: CGFloat = 16

    /// A row's height: one line for the title and one for each line of its subtitle.
    static func height(of item: NSMenuItem) -> CGFloat {
        guard let subtitle = item.subtitle else {
            return rowHeight
        }
        return subtitledHeight + CGFloat(max(subtitle.split(separator: "\n", omittingEmptySubsequences: false).count - 1, 0)) * subtitleLine
    }

    /// How far images and titles move right for the checkmark column: only when an item of `menu` is on.
    static func stateShift(of menu: NSMenu) -> CGFloat {
        menu.items.contains { $0.state == .on } ? stateColumn : 0
    }

    /// The menu drawn.
    private let shownMenu: NSMenu
    /// The index of the highlighted row, if any.
    private let highlighted: Int?
    /// Each item's frame, top down, in the view's flipped coordinates.
    private(set) var rowFrames: [NSRect] = []

    /// A picture of `menu` with `highlighted` drawn as the row under the pointer.
    init(menu: NSMenu, highlighted: Int? = nil) {
        shownMenu = menu
        self.highlighted = highlighted
        super.init(frame: .zero)
        let width = Self.width(of: menu)
        var y = Self.padding
        for item in menu.items where !item.isHidden {
            let height = item.isSeparatorItem ? Self.separatorHeight : Self.height(of: item)
            rowFrames.append(NSRect(x: 0, y: y, width: width, height: height))
            y += height
        }
        setFrameSize(NSSize(width: width, height: y + Self.padding))
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override var isFlipped: Bool {
        true
    }

    /// The frame of the visible item at `index` of the menu's items, in the picture.
    func frame(ofItemAt index: Int) -> NSRect? {
        let visible = shownMenu.items.indices.filter { !shownMenu.items[$0].isHidden }
        guard let position = visible.firstIndex(of: index), rowFrames.indices.contains(position) else {
            return nil
        }
        return rowFrames[position]
    }

    /// Draws the panel and its rows in the view's appearance.
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let panel = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        (dark ? NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1) : NSColor(srgbRed: 0.965, green: 0.965, blue: 0.965, alpha: 1)).setFill()
        panel.fill()
        (dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.14)).setStroke()
        panel.lineWidth = 1
        panel.stroke()
        let visible = shownMenu.items.filter { !$0.isHidden }
        let label = dark ? NSColor(white: 1, alpha: 0.88) : NSColor(white: 0, alpha: 0.85)
        let secondary = dark ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.5)
        let tertiary = dark ? NSColor(white: 1, alpha: 0.3) : NSColor(white: 0, alpha: 0.28)
        let shift = Self.stateShift(of: shownMenu)
        for (position, item) in visible.enumerated() {
            let row = rowFrames[position]
            if item.isSeparatorItem {
                (dark ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.1)).setFill()
                NSRect(x: 10, y: row.midY - 0.5, width: row.width - 20, height: 1).fill()
                continue
            }
            let index = shownMenu.items.firstIndex { $0 === item }
            let isHighlighted = index != nil && index == highlighted && item.isEnabled
            if isHighlighted {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: row.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5).fill()
            }
            let ink = isHighlighted ? NSColor.white : (item.isEnabled ? label : tertiary)
            let titleTop = row.minY + (item.subtitle == nil ? (row.height - 17) / 2 : 4)
            if item.state == .on {
                NSAttributedString(string: "✓", attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: ink]).draw(at: NSPoint(x: 9, y: titleTop))
            }
            if let image = item.image {
                let side = min(image.size.height, 20)
                let rect = NSRect(x: shift + Self.imageInset + (16 - side) / 2, y: row.minY + (Self.rowHeight - side) / 2 + (item.subtitle == nil ? 0 : 2), width: side, height: side)
                if image.isTemplate {
                    Self.tinted(image, ink).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: item.isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
                }
            }
            Self.title(of: item, ink: ink, keepColours: !isHighlighted && item.isEnabled).draw(at: NSPoint(x: shift + Self.titleInset, y: titleTop))
            if let subtitle = item.subtitle {
                for (line, text) in subtitle.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    NSAttributedString(string: String(text), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: isHighlighted ? NSColor.white : secondary])
                        .draw(at: NSPoint(x: shift + Self.titleInset, y: titleTop + 18 + CGFloat(line) * Self.subtitleLine))
                }
            }
            if let badge = Self.badgeText(of: item) {
                let text = NSAttributedString(string: badge, attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.white])
                let size = text.size()
                let capsule = NSRect(x: row.maxX - 14 - size.width - 12, y: row.minY + (Self.rowHeight - 18) / 2, width: size.width + 12, height: 18)
                NSColor.systemRed.setFill()
                NSBezierPath(roundedRect: capsule, xRadius: 9, yRadius: 9).fill()
                text.draw(at: NSPoint(x: capsule.minX + 6, y: capsule.midY - size.height / 2))
            }
            let trailing: String? = item.submenu != nil ? "›" : Self.keyText(of: item)
            if let trailing {
                let text = NSAttributedString(
                    string: trailing, attributes: [.font: NSFont.menuFont(ofSize: item.submenu != nil ? 16 : 13), .foregroundColor: isHighlighted ? NSColor.white : secondary])
                let size = text.size()
                text.draw(at: NSPoint(x: row.maxX - 14 - size.width, y: row.minY + (Self.rowHeight - size.height) / 2))
            }
        }
    }

    /// `item`'s title as drawn: its attributed runs with the menu font where a run names none, in `ink` where a run names
    /// no colour or where `keepColours` is false (a highlighted or disabled row).
    static func title(of item: NSMenuItem, ink: NSColor, keepColours: Bool) -> NSAttributedString {
        guard let attributed = item.attributedTitle else {
            return NSAttributedString(string: item.title, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: ink])
        }
        let paragraph = ViewTreeIsland.paragraphStyle(of: attributed)
        let title = NSMutableAttributedString()
        for run in attributed.displayRuns {
            var attributes: [NSAttributedString.Key: Any] = [.font: run.font ?? NSFont.menuFont(ofSize: 13), .foregroundColor: keepColours ? (run.colour ?? ink) : ink]
            if let paragraph {
                attributes[.paragraphStyle] = paragraph
            }
            title.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return title
    }

    /// The picture's pixels at `scale`, in `appearance`, drawn into a bitmap Core Graphics owns.
    func image(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        self.appearance = appearance
        guard let context = ViewTreeIsland.bitmapContext(width: Int(bounds.width * scale), height: Int(bounds.height * scale)) else {
            return nil
        }
        context.translateBy(x: 0, y: bounds.height * scale)
        context.scaleBy(x: scale, y: -scale)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        appearance.performAsCurrentDrawingAppearance {
            draw(bounds)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// The width a menu's rows need: the widest title (an attributed one with its tab stops), its key, and the paddings.
    static func width(of menu: NSMenu) -> CGFloat {
        var widest: CGFloat = 0
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            let title = item.attributedTitle ?? NSAttributedString(string: item.title, attributes: [.font: NSFont.menuFont(ofSize: 13)])
            let tabEnd = ViewTreeIsland.paragraphStyle(of: title)?.tabStops.map(\.location).max() ?? 0
            let subtitle = item.subtitle.map { NSAttributedString(string: $0, attributes: [.font: NSFont.menuFont(ofSize: 11)]).size().width } ?? 0
            let key = keyText(of: item).map { NSAttributedString(string: $0, attributes: [.font: NSFont.menuFont(ofSize: 13)]).size().width + 24 } ?? 0
            let arrow: CGFloat = item.submenu == nil ? 0 : 24
            let badge = badgeText(of: item).map { NSAttributedString(string: $0, attributes: [.font: NSFont.menuFont(ofSize: 11)]).size().width + 24 } ?? 0
            widest = max(widest, max(title.size().width, tabEnd, subtitle) + key + arrow + badge)
        }
        return max(ceil(stateShift(of: menu) + titleInset + widest + 18), 200)
    }

    /// The words of `item`'s badge, if it has one: its string, or its count.
    static func badgeText(of item: NSMenuItem) -> String? {
        guard let badge = item.badge else {
            return nil
        }
        if let string = badge.stringValue, !string.isEmpty {
            return string
        }
        return badge.itemCount > 0 ? String(badge.itemCount) : nil
    }

    /// A key equivalent as a menu writes it (⌘T, ⇧⌘R).
    static func keyText(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else {
            return nil
        }
        var text = ""
        let modifiers = item.keyEquivalentModifierMask
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + item.keyEquivalent.uppercased()
    }

    /// `image`, a template, filled with `colour`.
    static func tinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

/// Puts menu pictures over a window render, where the menus open, and writes the result beside the render.
@MainActor
enum MenuComposite {
    /// Draws `pictures` (each with its top-left corner in the window's points, from its top-left) over the window render
    /// at `png` (at `scale`) in `appearance`, and writes the composite to `destination`.
    static func write(over png: URL, scale: CGFloat, pictures: [(MenuPicture, NSPoint)], appearance: NSAppearance, to destination: URL) throws {
        guard let source = CGImageSourceCreateWithURL(png as CFURL, nil), let window = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw MenuCompositeFailure.unreadable(png)
        }
        let size = CGSize(width: window.width, height: window.height)
        guard let context = ViewTreeIsland.bitmapContext(width: window.width, height: window.height) else {
            throw MenuCompositeFailure.unwritable(destination)
        }
        context.draw(window, in: CGRect(origin: .zero, size: size))
        for (picture, origin) in pictures {
            guard let image = picture.image(scale: scale, appearance: appearance) else {
                continue
            }
            let rect = CGRect(
                x: origin.x * scale, y: size.height - origin.y * scale - CGFloat(image.height), width: CGFloat(image.width), height: CGFloat(image.height))
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 24 * scale, color: CGColor(gray: 0, alpha: 0.28))
            context.addPath(NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: MenuPicture.radius * scale, yRadius: MenuPicture.radius * scale).cgPath)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            context.restoreGState()
            context.draw(image, in: rect)
        }
        guard let composite = context.makeImage(), let data = NSBitmapImageRep(cgImage: composite).representation(using: .png, properties: [:]) else {
            throw MenuCompositeFailure.unwritable(destination)
        }
        try data.write(to: destination, options: .atomic)
    }
}

/// Why a menu composite could not be written.
enum MenuCompositeFailure: Error {
    /// The window render did not read.
    case unreadable(URL)
    /// The composite did not encode or write.
    case unwritable(URL)
}
