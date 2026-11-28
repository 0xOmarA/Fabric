import AppKit
import FabricComponents
import FabricTestTime
import Foundation
import Testing

/// The date pill's painted geometry and its native menu in two placements, two widths and four appearances.
@MainActor
struct DatePillTests {
    /// Conversation and open-thread viewport widths.
    nonisolated static let widths: [CGFloat] = [901, 360]

    /// Asserts the production view's centre, rule, title and chevron spacing independently of its metric values.
    @Test(arguments: ComponentGalleryAppearance.allCases, widths)
    func dividerAndStickyShareTheMeasuredCapsule(appearance: ComponentGalleryAppearance, width: CGFloat) throws {
        // Arrange
        let view = Self.pill(appearance)
        let size = CGSize(width: width, height: 41)
        view.frame.size = size
        view.userInterfaceLayoutDirection = .rightToLeft

        // Act
        let divider = view.divider(label: "Tuesday")
        let pill = try #require(divider.pill)
        let dividerBitmap = try Self.render(view, showing: divider, size: size, appearance: appearance)
        let inline = view.presentation
        let stickyBitmap = try Self.render(view, showing: .sticky(pill), size: size, appearance: appearance)
        let sticky = view.presentation
        let hit = view.hitTest(CGPoint(x: pill.frame.midX, y: pill.frame.midY))

        // Assert
        #expect(view.metrics.rule(width: width) == CGRect(x: 0, y: 20, width: width, height: 1))
        #expect(pill.frame.height == 24 && pill.frame.midY == 20.5)
        #expect(abs(pill.frame.midX - width / 2) <= 0.5)
        #expect(pill.labelFrame.maxX == pill.frame.maxX - 15)
        #expect(pill.chevronFrame.minX == pill.frame.minX + 10 && pill.chevronFrame.width == 7)
        #expect(pill.chevronFrame.maxX == pill.labelFrame.minX - 7)
        #expect(inline == .divider(rule: CGRect(x: 0, y: 20, width: width, height: 1), pill: pill) && sticky == .sticky(pill))
        let ruleY = dividerBitmap.pixelsHigh / 2
        let rulePixel = try Self.pixel(in: dividerBitmap, x: 2, y: ruleY)
        let noRulePixel = try Self.pixel(in: stickyBitmap, x: 2, y: ruleY)
        #expect(rulePixel != noRulePixel)
        #expect(view.label == "Tuesday" && view.clipsToBounds)
        #expect(!view.isAccessibilityElement() && hit == nil)
    }

    /// Mouse and VoiceOver use the same 24 pt button in both placements, and disabled choices stay inert.
    @Test(arguments: ComponentGalleryAppearance.allCases, widths)
    func bothPlacementsOpenFromTheirWholeCapsule(appearance: ComponentGalleryAppearance, width: CGFloat) async throws {
        // Arrange
        _ = NSApplication.shared
        let host = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 41))
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let view = Self.pill(appearance)
        view.frame = host.bounds
        host.addSubview(view)
        view.appearance = NSAppearance(named: appearance.appearance)
        var reached: [String] = []
        var presented: [(titles: [String], y: CGFloat)] = []
        let opens = AsyncStream<Void>.makeStream()
        var commands = opens.stream.makeAsyncIterator()
        view.menuSource = {
            [[.init("Jump to Latest") { reached.append("latest") }], [.init("Yesterday", run: nil)]]
        }
        view.menuPresenter = { menu, point, _ in
            presented.append((titles: menu.items.filter { !$0.isSeparatorItem }.map(\.title), y: point.y))
            if let latest = menu.items.first, let action = latest.action {
                NSApplication.shared.sendAction(action, to: latest.target, from: latest)
            }
            if let yesterday = menu.items.last, !yesterday.isEnabled {
                reached.append("offline")
            }
            opens.continuation.yield(())
        }
        let inline = view.divider(label: "Tuesday")
        let layout = try #require(inline.pill)

        // Act
        var hits: [Bool] = []
        var spokenDoesPress: [Bool] = []
        for (name, state) in [("inline", inline), ("sticky", .sticky(layout))] {
            view.show(state)
            let button = try #require(view.menuButton)
            let point = view.convert(CGPoint(x: layout.chevronFrame.midX, y: layout.chevronFrame.midY), to: host)
            let rule = view.convert(CGPoint(x: 1, y: layout.frame.midY), to: host)
            hits.append(view.hitTest(point) === button && view.hitTest(rule) == nil)
            button.performClick(nil)
            _ = await commands.next()
            let accepted = button.cell?.accessibilityPerformPress() == true
            spokenDoesPress.append(accepted)
            if accepted { _ = await commands.next() }
            let size = host.frame.size
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
                let panel = MessageGalleryPictures.panel(host.bounds)
                view.removeFromSuperview()
                panel.addSubview(view)
                return panel
            })
            try MessageGalleryPictures.save(bitmap, as: "date-menu-\(name)-\(appearance)-\(Int(width))")
            host.addSubview(view)
        }
        opens.continuation.finish()
        let finalButton = view.menuButton
        view.show(.hidden)

        // Assert
        #expect(hits == [true, true])
        #expect(spokenDoesPress == [true, true])
        #expect(finalButton?.frame == layout.frame && finalButton?.frame.height == 24)
        #expect(finalButton?.cell?.accessibilityRole() == .popUpButton && finalButton?.cell?.accessibilityLabel() == "Tuesday")
        #expect(presented.map(\.titles) == Array(repeating: ["Jump to Latest", "Yesterday"], count: 4))
        #expect(presented.map(\.y) == Array(repeating: layout.frame.maxY + 4, count: 4))
        #expect(reached == Array(repeating: ["latest", "offline"], count: 4).flatMap { $0 } && view.menuButton == nil)
    }

    /// The 24 pt floating treatment crossfades, then stays put for 1.5 s before a 150 ms departure.
    /// Each step of the linger says itself before it sleeps, and every linger ends hidden, fade or no fade: the test reads
    /// only steps that must follow, so a date that never fades shows "hidden" where "departing" belongs and fails at once
    /// instead of parking the run (N28F-7).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func floatingDateLingersAndFadesWithoutMovingTheButton(appearance: ComponentGalleryAppearance) async throws {
        // Arrange
        let pill = Self.pill(appearance)
        pill.frame = CGRect(x: 0, y: 0, width: 320, height: 41)
        pill.menuSource = { [[.init("Jump to Latest") {}]] }
        let layout = pill.measure(label: "Wednesday", top: 8)
        let clock = ManualClock()
        let steps = AsyncStream<String>.makeStream()
        let start = clock.now
        var next = steps.stream.makeAsyncIterator()

        // Act
        pill.showFloating(layout, material: .glass, fadeSeconds: 0.15)
        let glass = try #require(pill.subviews.first { $0 is NSGlassEffectView })
        let entry = pill.layer?.animation(forKey: "opacity") as? CABasicAnimation
        let fill = (glass as? NSGlassEffectView)?.contentView?.layer?.animation(forKey: "backgroundColor") as? CABasicAnimation
        let initialTarget = pill.menuButton?.frame
        let size = pill.bounds.size
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size))
            let floating = Self.pill(appearance)
            floating.menuSource = { [[.init("Jump to Latest") {}]] }
            floating.frame = panel.bounds
            floating.showFloating(layout, material: .glass, fadeSeconds: 0)
            panel.addSubview(floating)
            return panel
        })
        pill.linger(
            wait: {
                steps.continuation.yield("lingering")
                try await clock.sleep(until: start.advanced(by: .milliseconds(1500)), tolerance: nil)
            },
            fade: {
                steps.continuation.yield("departing")
                try await clock.sleep(until: start.advanced(by: .milliseconds(1650)), tolerance: nil)
            },
            fadeSeconds: 0.15,
            ended: { steps.continuation.yield("hidden") })
        let lingering = await next.next()
        await clock.sleepers(atLeast: 1)
        await clock.advance(by: .milliseconds(1499))
        let visibleBeforeLingerEnds = !pill.isHidden && pill.menuButton?.frame == initialTarget
        await clock.advance(by: .milliseconds(1))
        let departing = await next.next()
        let exit = pill.layer?.animation(forKey: "opacity") as? CABasicAnimation
        let displayedDuringDeparture = !pill.isHidden && pill.menuButton == nil && pill.isDeparting
        var hidden = departing
        if departing == "departing" {
            await clock.sleepers(atLeast: 1)
            await clock.advance(by: .milliseconds(150))
            hidden = await next.next()
        }
        steps.continuation.finish()

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "floating-date-motion-\(appearance)")
        #expect(initialTarget == layout.frame && layout.frame.height == 24)
        #expect(glass.frame == layout.frame)
        #expect(entry?.duration == 0.15 && fill?.duration == 0.15)
        #expect(visibleBeforeLingerEnds)
        #expect(lingering == "lingering")
        #expect(departing == "departing" && displayedDuringDeparture && exit?.duration == 0.15)
        #expect(hidden == "hidden" && pill.isHidden)
    }

    /// Reduced transparency uses an opaque capsule, and Reduced Motion removes it without a fade.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func floatingDateCanUseAnInstantOpaqueAlternative(appearance: ComponentGalleryAppearance) async throws {
        // Arrange
        let pill = Self.pill(appearance)
        let size = CGSize(width: 320, height: 41)
        pill.frame.size = size
        let layout = pill.measure(label: "Wednesday", top: 8)
        let completed = AsyncStream<Bool>.makeStream()
        var phases = completed.stream.makeAsyncIterator()

        // Act
        pill.showFloating(layout, material: .opaque, fadeSeconds: 0)
        let glass = try #require(pill.subviews.first { $0 is NSGlassEffectView })
        let usedOpaquePlate = glass.isHidden && pill.material == .opaque
        let entry = pill.layer?.animation(forKey: "opacity")
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size))
            panel.addSubview(pill)
            return panel
        })
        pill.linger(wait: {}, fade: { completed.continuation.yield(false) }, fadeSeconds: 0) {
            completed.continuation.yield(true)
            completed.continuation.finish()
        }
        let instant = await phases.next()

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "floating-date-opaque-\(appearance)")
        #expect(usedOpaquePlate && entry == nil)
        #expect(instant == true && pill.isHidden)
    }

    /// A new divider must push the pill out of its old day. Hiding it must clear its label while a divider can keep its rule.
    @Test(arguments: ComponentGalleryAppearance.allCases, widths)
    func departingPillClipsAndClears(appearance: ComponentGalleryAppearance, width: CGFloat) throws {
        // Arrange
        let view = Self.pill(appearance)
        let size = CGSize(width: width, height: 41)
        view.frame.size = size
        let top = try #require(view.metrics.stickyTop(separatorTop: 0, nextSeparatorTop: 103.5, viewportTop: 100))
        let layout = view.measure(label: "Wednesday", top: top)

        // Act
        _ = try Self.render(view, showing: .sticky(layout), size: size, appearance: appearance)
        let visible = layout.frame.intersection(view.bounds)
        let clipped = view.clipsToBounds
        _ = try Self.render(view, showing: view.divider(label: nil), size: size, appearance: appearance)
        let ruleOnly = (showing: !view.isHidden, label: view.label)
        _ = try Self.render(view, showing: .hidden, size: size, appearance: appearance)

        // Assert
        #expect(clipped && visible.height == 3.5)
        #expect(view.metrics.stickyTop(separatorTop: 0, nextSeparatorTop: 100, viewportTop: 100) == nil)
        #expect(ruleOnly.showing && ruleOnly.label == nil)
        #expect(view.isHidden && view.label == nil && view.presentation.pill == nil)
    }

    /// Clearance is tested at the pill's edge, 8.5 pt inside the 41 pt divider.
    @Test func inlineClearanceUsesThePillEdge() {
        // Arrange
        let metrics = DatePillMetrics(dividerHeight: 41, pillHeight: 24)
        let viewportTop: CGFloat = 127
        let cover: CGFloat = 28

        // Act
        let clipped = metrics.inlineClearsCover(separatorTop: 146, viewportTop: viewportTop, cover: cover)
        let clear = metrics.inlineClearsCover(separatorTop: 146.5, viewportTop: viewportTop, cover: cover)

        // Assert
        #expect(!clipped && clear)
    }

    /// A pill using independent design measurements and a high-contrast fixture without a shadow.
    static func pill(_ appearance: ComponentGalleryAppearance) -> DatePillView {
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 7, weight: .semibold, scale: .medium))
        return DatePillView(
            metrics: DatePillMetrics(dividerHeight: 41, pillHeight: 24),
            font: .systemFont(ofSize: 13, weight: .bold),
            chevron: chevron
        ) { _ in
            let shadow = DatePillShadow(offset: CGSize(width: 0, height: -1), blur: 2, colour: .black.withAlphaComponent(0.1))
            return DatePillPalette(
                ink: .labelColor, fill: .windowBackgroundColor, edge: .separatorColor,
                shadow: appearance.increasedContrast ? nil : shadow, floatingFill: .controlBackgroundColor)
        }
    }

    /// Reads a four-byte pixel from the gallery's bitmap without colour-space conversion.
    static func pixel(in bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> Data {
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32)
        let start = y * image.bytesPerRow + x * 4
        let end = start + 4
        try #require(end <= data.count)
        return data[start..<end]
    }

    /// Renders the selected presentation using the same view that changes state.
    static func render(
        _ view: DatePillView, showing presentation: DatePillPresentation, size: CGSize, appearance: ComponentGalleryAppearance
    ) throws -> NSBitmapImageRep {
        let bitmap = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let host = NSView(frame: CGRect(origin: .zero, size: size))
            host.addSubview(view)
            view.show(presentation)
            return host
        }
        return try #require(bitmap)
    }
}
