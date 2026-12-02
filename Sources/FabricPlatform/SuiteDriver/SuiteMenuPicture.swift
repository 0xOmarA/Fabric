internal import AppKit

/// Draws the live menu's validated items using native menu cells without starting system menu tracking.
@MainActor
enum SuiteMenuPicture {
    static func save(_ menu: NSMenu, into folder: URL) -> URL? {
        let view = MenuItemsView(menu.items.filter { !$0.isHidden })
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        let url = folder.appending(path: "last-menu-items.png")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    private final class MenuItemsView: NSView {
        let items: [NSMenuItem]
        let heights: [CGFloat]
        init(_ items: [NSMenuItem]) {
            self.items = items
            heights = items.map { $0.isSeparatorItem ? 9 : (($0.subtitle ?? "").isEmpty ? 24 : 42) }
            let width = items.flatMap { [$0.title, $0.subtitle ?? ""] }.map {
                ($0 as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 14)]).width
            }.max() ?? 0
            super.init(frame: CGRect(x: 0, y: 0, width: ceil(width) + 48, height: heights.reduce(12, +)))
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
            var y: CGFloat = 6
            for (item, height) in zip(items, heights) {
                let cell = NSMenuItemCell(textCell: item.title)
                cell.menuItem = item
                let row = CGRect(x: 8, y: y, width: bounds.width - 16, height: height)
                if item.isSeparatorItem {
                    cell.drawSeparatorItem(withFrame: row, in: self)
                } else {
                    let font = item.isSectionHeader ? NSFont.boldSystemFont(ofSize: 14) : NSFont.menuFont(ofSize: 14)
                    (item.title as NSString).draw(at: CGPoint(x: 16, y: y + 3), withAttributes:
                        [.font: font, .foregroundColor: item.isEnabled || item.isSectionHeader ? NSColor.labelColor : NSColor.secondaryLabelColor])
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        (subtitle as NSString).draw(at: CGPoint(x: 16, y: y + 22), withAttributes:
                            [.font: NSFont.menuFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
                    }
                }
                y += height
            }
        }
    }
}
