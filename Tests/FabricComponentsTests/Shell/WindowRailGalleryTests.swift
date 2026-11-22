import AppKit
import FabricComponents
import Testing

/// The rail's fixed controls and its scroll region share the same measured frame.
@MainActor
struct WindowRailGalleryTests {
    /// The content stays clipped while step and live gestures follow the same pitch.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func railColumnKeepsItsControlsAndScrollEdges(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let frame = CGSize(width: 72, height: 510)
        let field = WindowFieldSurface(frame: CGRect(origin: .zero, size: frame), opaque: true)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink = dark && !appearance.increasedContrast ? Self.colour(0xFBEFFF) : .white
        let backdrop = Self.colour(dark ? 0x250427 : 0x4F1852)
        let colour = backdrop.cgColor
        field.layer?.backgroundColor = colour
        let fieldBounds = CGRect(origin: .zero, size: frame)
        field.artwork = {
            WindowFieldArtwork { context, dirty in
                context.setFillColor(colour)
                context.fill(dirty ?? fieldBounds)
            }
        }
        let measure = WindowFieldSurface.RailPitch(pitch: 44, tileSide: 32, firstTileTop: 6, fadeWidth: 12)
        let column = WindowFieldSurface.RailColumn(
            tile: 36, accountTop: 12, tabTop: 16, tabPitch: 60, labelGap: 3, createFromBottom: 108,
            avatarFromBottom: 60, fadeSpace: 12)
        let viewport = WindowFieldSurface.RailViewport(measure: measure)
        viewport.useField(field) { context, dirty in
            context.setFillColor(colour)
            context.fill(dirty)
        }
        let scroll = WindowFieldSurface.RailScrollView(measure: measure)
        let document = FlippedContainerView(frame: CGRect(x: 0, y: 0, width: 72, height: 352))
        scroll.documentView = document
        viewport.show(scroll)
        let account = Self.button(kind: .account, title: "E", radius: 10)
        let tab = Self.button(kind: .tab, title: "", radius: 10)
        let mentions = Self.button(kind: .tab, title: "", radius: 10)
        let create = Self.button(kind: .create, title: "", radius: 18)
        let own = Self.button(kind: .profile, title: "", radius: 10)
        let captions = ["Home", "Mentions"].map { WindowFieldSurface.RailColumn.caption($0, font: .systemFont(ofSize: 11)) }
        let rule = WindowFieldSurface.RailColumn.rule()
        rule.isHidden = false
        let controls: [NSView] = [account.native, tab.native, mentions.native, create.native, own.native, rule, viewport] + captions
        controls.forEach(field.addSubview)
        column.place(in: field.bounds, account: account.native, tabs: [tab.native, mentions.native], captions: captions,
                     create: create.native, avatar: own.native, rule: rule, spaces: viewport)
        column.paint(captions: captions, rule: rule, ink: ink)
        let (selected, hover, createFill): (CGFloat, CGFloat, CGFloat) = switch appearance {
        case .light: (0.24, 0.14, 0.22)
        case .dark: (0.22, 0.12, 0.20)
        case .increasedLight: (0.32, 0.20, 0.28)
        case .increasedDark: (0.26, 0.18, 0.26)
        }
        let palette = ActionButtonView.RailTileDecoration.Colours(
            glyph: ink, selected: .white.withAlphaComponent(selected), hover: .white.withAlphaComponent(hover),
            account: Self.colour(appearance.increasedContrast ? 0xD1D2D3 : 0xABACAE),
            initials: Self.colour(appearance.increasedContrast ? 0x000000 : 0x1D1C1D), dot: ink,
            create: .white.withAlphaComponent(createFill), selectedEdge: appearance.increasedContrast ? ink.cgColor : nil)
        let marks = ["house.fill", "at.circle", "plus"]
        account.plate.paint(.init(menuOpen: true), colours: palette)
        tab.plate.paint(.init(selected: true), colours: palette, image: Self.glyph(marks[0]))
        mentions.plate.paint(.init(focused: true), colours: palette, image: Self.glyph(marks[1]))
        create.plate.paint(.init(hovered: true), colours: palette, image: Self.glyph(marks[2]))
        create.plate.turn(menuOpen: true, duration: 0)
        own.plate.paint(.init(), colours: palette)
        own.native.image = Self.glyph("person.crop.circle.fill")
        own.native.contentTintColor = ink
        let spaces = (0..<8).map { index in
            let space = Self.button(kind: .space, title: "S\(index + 1)", radius: 8)
            space.native.frame = CGRect(x: 20, y: measure.tileTop(at: index), width: 32, height: 32)
            document.addSubview(space.native)
            space.plate.paint(.init(selected: index == 1, unread: index == 2), colours: palette)
            space.plate.place(unread: index == 2)
            return space
        }
        for part in [account, tab, mentions, create, own] { part.plate.place(unread: false) }

        // Act
        let top = try #require(ComponentGallery.bitmap(size: frame, appearance: appearance) { _ in field })
        try FrameGalleryPicture.write(top, named: "window-rail-top-\(appearance)")
        let background = top.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB)
        let topFlags = (viewport.topFade.isHidden, viewport.bottomFade.isHidden)
        scroll.step(scrollingDeltaY: -1)
        let step = scroll.contentView.bounds.minY
        scroll.isLiveScrolling = true
        scroll.contentView.scroll(to: CGPoint(x: 0, y: step + 12))
        scroll.reflectScrolledClipView(scroll.contentView)
        let live = scroll.contentView.bounds.minY
        let dragged = try #require(ComponentGallery.bitmap(size: frame, appearance: appearance) { _ in field })
        try FrameGalleryPicture.write(dragged, named: "window-rail-live-\(appearance)")
        let middleFlags = (viewport.topFade.isHidden, viewport.bottomFade.isHidden)
        scroll.isLiveScrolling = false
        scroll.contentView.scroll(to: CGPoint(x: 0, y: document.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        viewport.placeFades()

        // Assert
        #expect((background?.alphaComponent ?? 0) > 0.95)
        #expect((background?.redComponent ?? 0) > (background?.greenComponent ?? 1))
        #expect(viewport.topFade.hitTest(.zero) == nil && viewport.bottomFade.hitTest(.zero) == nil)
        #expect(topFlags.0 && !topFlags.1 && !middleFlags.0 && !middleFlags.1)
        #expect(step == 44 && live == step + 12)
        #expect(!viewport.topFade.isHidden && viewport.bottomFade.isHidden)
        #expect(create.native.frame.minY >= viewport.frame.maxY + 12 && own.native.frame.minY > create.native.frame.maxY)
        #expect(abs(create.plate.plusAngle + .pi / 4) < 0.001 && create.plate.plusTurn == nil)
        #expect(account.plate.ringStroke != nil && tab.plate.drawsChosen(palette.selected.cgColor))
        #expect(tab.native.layer?.borderWidth == (appearance.increasedContrast ? 1 : 0))
        #expect(mentions.plate.drawnFocusRing?.bounds.size == CGSize(width: 44, height: 44))
        #expect(spaces[1].plate.plateBounds?.size == CGSize(width: 36, height: 36))
        #expect(spaces[2].plate.dotFrame.midX > spaces[2].native.bounds.maxX)
    }

    /// The fixture uses the measured rail colours without importing the window's theme.
    private static func colour(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// An interrupted turn of the + starts back from the angle on screen (B-53): closing the menu halfway through its
    /// opening turn returns from the eased halfway angle, never from the open −45°, and rests at 0.
    @Test func anInterruptedCreateTurnStartsFromTheDisplayedAngle() throws {
        // Arrange
        let create = Self.button(kind: .create, title: "", radius: 18)
        let open = -CGFloat.pi / 4

        // Act
        create.plate.turn(menuOpen: true, duration: 0.15, now: 100)
        let halfway = create.plate.displayedAngle(at: 100.075)
        create.plate.turn(menuOpen: false, duration: 0.15, now: 100.075)
        let back = try #require(create.plate.plusTurn as? CABasicAnimation)
        let from = try #require(back.fromValue as? CGFloat)
        let rest = create.plate.displayedAngle(at: 101)

        // Assert
        #expect(halfway < open * 0.5 && halfway > open * 0.9)
        #expect(abs(from - halfway) < 0.0001)
        #expect(back.toValue as? CGFloat == 0 && abs(rest) < 0.0001 && create.plate.plusAngle == 0)
    }

    /// Mounts the kit's painted state on the same kind of native button as the shell.
    private static func button(
        kind: ActionButtonView.RailTileDecoration.Kind, title: String, radius: CGFloat
    ) -> (native: ActionButtonView, plate: ActionButtonView.RailTileDecoration) {
        let native = ActionButtonView(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        native.isBordered = false
        native.title = ""
        native.imagePosition = .imageOnly
        let plate = ActionButtonView.RailTileDecoration(
            button: native, kind: kind, measure: .init(radius: radius, selectedRadius: 10, selectedOutset: 2, ringWidth: 2, ringRadius: 12),
            font: .systemFont(ofSize: 14, weight: .heavy))
        plate.initials.stringValue = title
        return (native, plate)
    }

    /// A gallery symbol has the same rendering mode and frame as a rail symbol.
    private static func glyph(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
    }
}
