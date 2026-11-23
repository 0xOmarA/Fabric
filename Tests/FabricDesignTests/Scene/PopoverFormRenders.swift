import AppKit
import FabricComponents
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Testing

/// Exercises the card and the grouped list with the app's palette and semantic type.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PopoverFormRenders {
    /// The card preserves its inside edge, clipped content and appearance-dependent shadow. Offscreen the window's
    /// appearance never reports Increase Contrast, so set C gives the card the display options' contrast, as a host does.
    @Test func cardRetainsItsSurfaceInEveryAppearance() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        var renders: [(RenderOutput, CGSize, Bool)] = []

        // Act
        for set in [RenderSet.a, .c] {
            for appearance in set.appearances {
                let content = AskToJoinPopoverController { _ in }
                let popover = CardPopover(content: content)
                popover.contrast = set.contrast == .high ? .increased : .standard
                let window = FormsRenderFixtures.cardWindow(popover)
                defer { window.close() }
                let output = try render(window, state: "card", appearance: appearance, contrast: set.contrast, size: popover.size, into: folder)
                renders.append((output, popover.frame.card.frame.size, popover.frame.layer?.shadowOpacity == 1))
            }
        }

        // Assert
        #expect(renders.count == 4)
        for (output, content, hasShadow) in renders {
            #expect(content.width == 300)
            #expect(output.sidecar.render.size.width == 348)
            #expect(output.sidecar.render.size.height == Int(content.height) + 48)
            #expect(hasShadow == (output.sidecar.render.contrast == .standard))
            #expect(RenderedText.contains("Send Request", in: RenderedText.texts(in: output.sidecar)))
        }
    }

    /// Groups with no people, timed and untimed entries, and overflow keep the title and row pitch.
    @Test func listKeepsItsTitleAboveLongGroups() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let short = [
            PopoverListRow(user: "@river:example.org", name: "River", detail: "10:20 AM"),
            PopoverListRow(user: "@lake:example.org", name: "Lake"),
        ]
        let long = short + (1...26).map { PopoverListRow(user: "@p\($0):example.org", name: "Person \($0)") }
        var renders: [(RenderOutput, AppKitPopoverListView, Int)] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, rows) in [("list-empty", []), ("list-short", short), ("list-scroll", long)] {
                let groups = [PopoverListGroup(title: "Tuesday", count: rows.count, rows: rows),
                              PopoverListGroup(title: "No Votes", count: 0, rows: [])]
                let controller = PopoverListController(content: PopoverListContent(title: "Poll Details", groups: groups))
                let rendered = controller.view.subviews.compactMap { $0 as? AppKitPopoverListView }
                let list = try #require(rendered.first)
                let size = list.frame.size
                let window = NSWindow(contentRect: list.frame, styleMask: .borderless, backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let backdrop = FixtureWindows.swatch(frame: list.frame, colour: FabricColor.color(.cardBackground))
                backdrop.addSubview(list)
                window.contentView = backdrop
                let output = try render(window, state: state, appearance: appearance, size: size, into: folder)
                renders.append((output, list, rows.count))
            }
        }

        // Assert
        #expect(renders.count == 6)
        for (output, list, people) in renders {
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("Poll Details", in: lines))
            #expect(RenderedText.contains("Tuesday", in: lines))
            #expect(list.lines.count == people + 2)
            #expect(list.lines.allSatisfy { $0.frame.height == 28 && $0.frame.width == list.scroll.contentSize.width })
            #expect(list.heading.frame.minY == list.scroll.frame.maxY + 9)
            #expect(output.sidecar.render.size.height == min(420, 36 + (people + 2) * 28 + 16))
            if people < 20 {
                #expect(RenderedText.contains("No Votes", in: lines))
            }
            if people > 0 {
                #expect(RenderedText.contains("River", in: lines))
                #expect(RenderedText.contains("10:20 AM", in: lines))
            }
        }
    }

    /// Receipt growth in the 1280 by 800 window keeps the whole selected Edit action below Search.
    @Test func actionCardGrowsBelowTheToolbar() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let size = CGSize(width: 1280, height: 800)
        let window = ShellWindow(size: size, movementLog: nil)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = FixtureWindows.swatch(frame: CGRect(origin: .zero, size: size), colour: FabricColor.color(.cardBackground))
        window.contentView = host
        let toolbar = FixtureWindows.swatch(frame: CGRect(x: 0, y: 740, width: size.width, height: 60), colour: FabricColor.color(.menuCardFill))
        host.addSubview(toolbar)
        window.toolbarContent = toolbar
        let search = FixtureWindows.label("Search", frame: CGRect(x: 630, y: 16, width: 240, height: 28), colour: FabricColor.color(.bodyText))
        toolbar.addSubview(search)
        let anchor = NSView(frame: CGRect(x: 833, y: 631, width: 24, height: 24))
        host.addSubview(anchor)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let edit = menu.addItem(withTitle: "Edit message", action: nil, keyEquivalent: "e")
        edit.keyEquivalentModifierMask = []
        edit.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        menu.addItem(withTitle: "Copy link", action: nil, keyEquivalent: "")
        let disabled = menu.addItem(withTitle: "Delivery pending", action: nil, keyEquivalent: "")
        disabled.isEnabled = false
        menu.addItem(.separator())
        let destructive = menu.addItem(withTitle: "Delete message", action: nil, keyEquivalent: "")
        destructive.identifier = MenuCard.destructive

        // Act
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .besideLeading))
        defer { card.close(.cancelled) }
        card.view.highlight(0, opening: false)
        let opened = card.view.frame
        let first = try render(window, state: "menu-before-growth", appearance: .light, size: size, into: folder)
        for number in 1...28 {
            let receipt = menu.insertItem(withTitle: "Device \(number)", action: nil, keyEquivalent: "", at: number)
            if number == 1 { receipt.subtitle = "Delivered at 10:20" }
        }
        card.menuChanged()
        let grown = card.view.frame
        let selected = card.view.drawnFrame(ofItem: menu.index(of: edit))
        let after = try render(window, state: "menu-after-growth", appearance: .light, size: size, into: folder)

        // Assert
        #expect(first.sidecar.render.size == after.sidecar.render.size)
        #expect(grown.height > opened.height)
        #expect(grown.maxY <= toolbar.frame.minY - MenuCardViewport.margin)
        #expect(card.view.fittingSize.height > grown.height)
        #expect(card.view.highlighted == menu.index(of: edit))
        #expect(selected.height == AppKitMenuCardSurface.rowHeight)
        #expect(card.view.bounds.contains(selected))
    }

    /// Captures the popover as seen over the host palette, without opening a real popover.
    private func render(
        _ window: NSWindow, state: String, appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard,
        size: CGSize, into folder: RenderRunFolder
    ) throws -> RenderOutput {
        let key = try RenderKey(surface: "c-popover-forms", state: state, appearance: appearance, contrast: contrast,
                                size: DesignSize(width: Int(size.width), height: Int(size.height)))
        return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
    }
}
