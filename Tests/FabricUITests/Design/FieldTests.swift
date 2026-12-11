import AppKit
import FabricComponents
import FabricUI
import Foundation
import Testing

/// The field and the list frost (DESIGN.md C30, 2.7.3, 2.9.4, 2.9.5): drawn by one evaluator, static, and matched by
/// the wash at every point.
@MainActor
@Suite
struct FieldTests {
    /// The field and the wash carry no animation and draw 0 times while 200 rows scroll in a card over them, and once
    /// per trigger: a size change, an appearance change, a display-options change and a key-state change.
    @Test func fieldIsStatic() {
        // Arrange
        let shell = OffscreenShell(options: .fixed(.standard))
        shell.display()
        let start = shell.field.drawCount
        let rows = RowsScroller(rows: 200, in: shell.card.contentView)

        // Act
        rows.scrollThroughEveryRow { shell.display() }
        let afterScroll = shell.field.drawCount - start
        shell.window.setContentSize(NSSize(width: 1300, height: 820))
        shell.display()
        let afterResize = shell.field.drawCount - start
        shell.field.appearance = NSAppearance(named: shell.field.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .aqua : .darkAqua)
        shell.display()
        let afterAppearance = shell.field.drawCount - start
        shell.options.set(DisplayOptions(transparency: .reduced))
        shell.display()
        let afterOptions = shell.field.drawCount - start
        shell.state.update(keyState: .notKey)
        shell.display()
        let afterKey = shell.field.drawCount - start
        let fieldKeys: [String] = shell.field.layer?.animationKeys() ?? []
        let washKeys: [String] = shell.wash.layer?.animationKeys() ?? []

        // Assert
        #expect(rows.scrolled == 200)
        #expect(afterScroll == 0)
        #expect([afterResize, afterAppearance, afterOptions, afterKey] as [Int] == [1, 2, 3, 4])
        #expect(fieldKeys.isEmpty)
        #expect(washKeys.isEmpty)
    }

    /// The wash's pixels at its four corners inside the rounded pane, its middle and its edges are the field's colour
    /// at the same window point mixed with `listWash` at that height (2.7.3), within ΔE 1, after a resize, a divider
    /// drag, a collapse and an expand, in light and dark; outside the pane's rounded corners the unmixed field shows,
    /// read half a point in from the pane's corner, well outside its 6 pt arc (whose 45 degree point lies 1.76 pt in).
    @Test(arguments: [DesignAppearance.light, .dark])
    func listWashMatchesTheField(in appearance: DesignAppearance) throws {
        // Arrange
        let shell = OffscreenShell(options: .fixed(.standard))
        shell.field.appearance = appearance.appearance

        // Act
        var worst: Double = 0
        var outside: [Double] = []
        for step in WashStep.allCases {
            step.apply(to: shell)
            shell.display()
            let grid = try PixelGrid(GalleryRenderer.bitmap(of: shell.field))
            let pane = shell.wash.paneRectInField
            let painter = shell.field.painter
            for point in WashStep.samples(in: pane) {
                let expected = painter.paneColour(at: point, paneTop: pane.minY, paneHeight: pane.height)
                worst = max(worst, Double(grid.colour(atPoint: point).deltaE(to: expected)))
            }
            let corner = CGPoint(x: pane.minX + 0.5, y: pane.minY + 0.5)
            outside.append(Double(grid.colour(atPoint: corner).deltaE(to: painter.colour(at: corner))))
        }

        // Assert
        #expect(worst <= 1, "worst ΔE \(worst)")
        #expect(outside.allSatisfy { $0 <= 1 }, "\(outside)")
    }

    /// The painter's own numbers: light's field runs #4A154B at the rail's top to #3A0C3B at the trailing corner at
    /// OKLCH hue 327 with no lifts; dark draws its radial lift; Increase Contrast and Reduce Transparency draw the flat
    /// form; the inactive veil lowers lightness and chroma; right to left mirrors the gradient.
    @Test func fieldPainterFollowsTheTheme() {
        // Arrange
        let size = FieldPainter.referenceSize
        func painter(_ appearance: DesignAppearance, _ transparency: TransparencySetting = .standard, _ key: WindowKeyState = .key, _ direction: FieldDirection = .leftToRight) -> FieldPainter {
            FieldPainter(theme: .aubergine, size: size, conditions: FieldConditions(appearance: appearance, transparency: transparency, keyState: key, direction: direction))
        }

        // Act
        let light = painter(.light)
        let railTop = light.colour(at: CGPoint(x: 36, y: 50)), corner = light.colour(at: CGPoint(x: 1439, y: 899))
        let key = painter(.dark).colour(at: CGPoint(x: 330, y: 10)), notKey = painter(.dark, .standard, .notKey).colour(at: CGPoint(x: 330, y: 10))
        let leftToRight = light.colour(at: CGPoint(x: 100, y: 450)), rightToLeft = painter(.light, .standard, .key, .rightToLeft).colour(at: CGPoint(x: 1340, y: 450))

        // Assert
        #expect(railTop.deltaE(to: SRGBValue(hex: 0x4A154B)) < 2.5, "\(String(railTop.hex, radix: 16))")
        #expect(corner.deltaE(to: SRGBValue(hex: 0x3A0C3B)) < 1, "\(String(corner.hex, radix: 16))")
        #expect(abs(railTop.oklch.hue - 327) < 3 && abs(corner.oklch.hue - 327) < 3)
        #expect(light.lifts.isEmpty && painter(.dark).lifts.count == 1)
        #expect(painter(.dark, .reduced).lifts.isEmpty && painter(.highContrastDark).lifts.isEmpty)
        #expect(painter(.dark, .reduced).base == painter(.highContrastDark).base)
        #expect(notKey.oklch.lightness < key.oklch.lightness && notKey.oklch.chroma < key.oklch.chroma)
        #expect(leftToRight.deltaE(to: rightToLeft) < 0.5)
    }
}

/// An offscreen main-window shell for the field tests: a window never shown, the field as its content view, a list
/// wash at the S1 pane's place and a floating card at the conversation card's.
@MainActor
final class OffscreenShell {
    /// The window, deferred and never ordered in.
    let window: NSWindow
    /// The display options.
    let options: DisplayOptionsSource
    /// The shared field state.
    let state: FieldState
    /// The field.
    let field: FieldView
    /// The list wash.
    let wash: ListWashView
    /// The conversation card.
    let card: FloatingCardView

    /// A shell at 1440 x 900 following `options`.
    init(options: DisplayOptionsSource) {
        self.options = options
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        state = FieldState(options: options)
        field = FieldView(state: state, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        field.autoresizingMask = [.width, .height]
        wash = ListWashView(state: state, field: field, frame: CGRect(x: 72, y: 40, width: 260, height: 852))
        wash.autoresizingMask = [.height]
        card = FloatingCardView(options: options, frame: CGRect(x: 340, y: 40, width: 1092, height: 852))
        card.autoresizingMask = [.width, .height]
        window.contentView = field
        field.addSubview(wash)
        field.addSubview(card)
    }

    /// Lays out and draws whatever needs it, as a display pass does: the field and each view drawn from its state.
    func display() {
        window.layoutIfNeeded()
        field.displayIfNeeded()
        wash.displayIfNeeded()
    }

    /// Moves the divider: the list pane takes `width` and the card starts 8 pt after it, as the split view lays them out.
    func dragDivider(toListWidth width: CGFloat) {
        wash.setFrameSize(NSSize(width: width, height: wash.frame.height))
        let cardX = wash.frame.maxX + 8
        card.frame = CGRect(x: cardX, y: card.frame.minY, width: field.bounds.width - 8 - cardX, height: card.frame.height)
    }
}

/// A card's 200 rows in a scroll view, scrolled one row at a time.
@MainActor
final class RowsScroller {
    /// The scroll view.
    let scrollView: NSScrollView
    /// How many rows were scrolled to.
    private(set) var scrolled = 0
    /// The row count.
    let rows: Int

    /// `rows` 28 pt rows in a scroll view filling `host`.
    init(rows: Int, in host: NSView) {
        self.rows = rows
        scrollView = NSScrollView(frame: host.bounds)
        let document = NSView(frame: CGRect(x: 0, y: 0, width: host.bounds.width, height: CGFloat(rows) * 28))
        for index in 0..<rows {
            let row = NSTextField(labelWithString: "Row \(index)")
            row.frame = CGRect(x: 20, y: CGFloat(index) * 28, width: 200, height: 20)
            document.addSubview(row)
        }
        scrollView.documentView = document
        host.addSubview(scrollView)
    }

    /// Scrolls to every row in turn, calling `afterEach`.
    func scrollThroughEveryRow(_ afterEach: () -> Void) {
        for index in 0..<rows {
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: CGFloat(index) * 28))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            scrolled += 1
            afterEach()
        }
    }
}

/// The states `listWashMatchesTheField` checks the wash in.
enum WashStep: CaseIterable {
    /// At rest at 1440 x 900.
    case rest
    /// After the window is resized.
    case resize
    /// After the divider is dragged to 320 pt.
    case dividerDrag
    /// Collapsed to the 56 pt icon-only width.
    case collapse
    /// Expanded back to 260 pt.
    case expand

    /// Applies the step to the shell.
    @MainActor
    func apply(to shell: OffscreenShell) {
        switch self {
        case .rest: break
        case .resize: shell.window.setContentSize(NSSize(width: 1180, height: 760))
        case .dividerDrag: shell.dragDivider(toListWidth: 320)
        case .collapse: shell.dragDivider(toListWidth: 56)
        case .expand: shell.dragDivider(toListWidth: 260)
        }
    }

    /// The four corners inside the rounded pane, the middle and the middle of each edge, 14 pt inside.
    static func samples(in pane: CGRect) -> [CGPoint] {
        let inset: CGFloat = 14
        let xs = [pane.minX + inset, pane.midX, pane.maxX - inset], ys = [pane.minY + inset, pane.midY, pane.maxY - inset]
        return xs.flatMap { x in ys.map { CGPoint(x: x, y: $0) } }
    }
}
