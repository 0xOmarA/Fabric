import AppKit
import FabricComponents
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestViews
import Testing

@testable import FabricUI

/// Account notices, their direct actions and the card for additional notices.
@MainActor
struct HealthSurfacesTests {
    static let wording = HealthWording(server: "example.org", user: "@you:example.org")

    @Test(arguments: [1, 2])
    func theSamePermissionActionWorksBesideRecoveryAtEitherSidebarHeight(_ limit: Int) throws {
        final class Actions: BannerActions {
            var received: [BannerButton] = []
            func perform(_ button: BannerButton) { received.append(button) }
        }
        let actions = Actions()
        let footer = HealthLinesView(actions: actions)
        footer.rowLimit = limit
        var dismissed: [HealthBanner] = []
        footer.dismissed = { dismissed.append($0) }
        let permission = HealthBanner.delivery(.notificationsNotAuthorized(.notDetermined))
        let recovery = HealthLine.of(.recoveryNotSetUp, wording: Self.wording)
        let request = HealthLine.of(permission, wording: Self.wording)
        footer.show([recovery, request])
        #expect(footer.rows.first?.line == recovery)
        let row = try #require(footer.rows.last)
        row.setFrameSize(NSSize(width: 275, height: row.rowHeight(forWidth: 275)))
        row.layout()
        let close = try #require(row.dismissButton)
        let link = try #require(row.button)
        #expect(row.line == request && link.title == "Allow notifications…")
        #expect(!close.frame.isEmpty && close.frame.minX > link.frame.maxX)
        link.performClick(nil)
        close.performClick(nil)
        #expect(actions.received == [.requestNotificationPermission])
        #expect(dismissed == [permission])
        footer.show([recovery, request, HealthLine.offline])
        #expect(footer.rows.last?.button?.title == "Notifications and more…")
    }

    /// A footer line's action on the list pane is Slack's sidebar link: borderless, 12.5 pt Lato Bold, underlined, in the
    /// pane's text colour, no key equivalent; in the drawn list of every line it is the `link` blue.
    @Test func lineActionsAreSlacksLinks() throws {
        let line = HealthLine.of(.delivery(.loginItemNeedsApproval), wording: Self.wording)

        let pane = HealthLineRowView(line: line, palette: .listPane) { _ in }
        let card = HealthLineRowView(line: line, palette: .popover) { _ in }
        let links = try [pane, card].map { try #require($0.button as? ContentLinkButton) }
        let fonts = links.map { Self.font(of: $0.attributedTitle) }
        let underlines = links.map { Self.underline(of: $0.attributedTitle) }

        #expect(links.allSatisfy { !$0.isBordered && $0.keyEquivalent.isEmpty && $0.title == "Open Login Items…" })
        #expect(fonts.map { $0?.fontName } == ["Lato-Bold", "Lato-Bold"])
        #expect(fonts.map { $0?.pointSize } == [12.5, 12.5])
        #expect(underlines == [.single, .single])
        #expect(links.map(\.ink) == [.theme(.listText), .fixed(.link)])
    }

    /// "This Mac isn't verified" in the sidebar's foot at the sidebar's width, 260 pt (the critic's A129): the whole
    /// sentence shows, both what this Mac cannot read and what others may not see, on as many lines as it needs; a line
    /// that does not need the person now takes two at most.
    @Test func theUnverifiedMacReminderShowsItsWholeSentenceInTheFoot() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = try #require(window.contentView)
        let footer = HealthLinesView(actions: NoActions())
        footer.frame = CGRect(x: 0, y: 0, width: 260, height: 300)
        host.addSubview(footer)
        let reminder = HealthLine.of(.thisMacUnverified, wording: Self.wording)
        let other = HealthLine.of(.delivery(.loginItemNeedsApproval), wording: Self.wording)

        footer.show([reminder])
        footer.layoutSubtreeIfNeeded()
        let row = try #require(footer.rows.first)
        let label = row.label
        let needed = label.attributedStringValue.boundingRect(
            with: CGSize(width: label.frame.width - 4, height: 1_000), options: [.usesLineFragmentOrigin]).height
        let otherRow = HealthLineRowView(line: other, palette: .listPane) { _ in }

        #expect(label.maximumNumberOfLines == 0)
        #expect(label.frame.height + 1 >= needed.rounded(.up), "the sentence needs \(needed) pt and has \(label.frame.height)")
        #expect(label.stringValue.hasSuffix("some people won't see what you send from it."))
        #expect(otherRow.label.maximumNumberOfLines == 2)
    }

    /// Details… opens Fabric's drawn card over the window's content, never a popover: a `cardBackground` card of radius 8
    /// with a 1 pt edge, 320 pt wide, 8 pt after the row with its bottom on the row's bottom, holding the whole sentence in
    /// 15 pt Lato; a click outside it closes it; "N more…" opens the same card listing every line, and new lines close it.
    @Test func detailsOpenFabricsDrawnCard() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = try #require(window.contentView)
        let footer = HealthLinesView(actions: NoActions())
        footer.frame = CGRect(x: 0, y: 0, width: 260, height: 200)
        host.addSubview(footer)
        let stalled = HealthLine.of(.delivery(.syncStalled), wording: Self.wording)
        footer.show([stalled])
        footer.layoutSubtreeIfNeeded()
        let row = try #require(footer.rows.first)

        row.button?.performClick(nil)
        let surface = try #require(footer.detail)
        let anchor = host.convert(row.bounds, from: row)
        let card = surface.card
        let words = Self.texts(in: card)
        let fonts = Self.fonts(in: card)
        let placed = (superview: host.subviews.contains(surface), frame: card.frame, radius: card.layer?.cornerRadius, edge: card.layer?.borderWidth)
        let popovers = Self.classes(in: host).filter { $0.contains("Popover") }
        surface.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        surface.mouseUp(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        let closedByClick = (detail: footer.detail == nil, gone: !host.subviews.contains(surface))
        let lines = [stalled, HealthLine.of(.offline, wording: Self.wording), HealthLine.of(.ownershipBlocked, wording: Self.wording)]
        footer.show(lines)
        footer.layoutSubtreeIfNeeded()
        footer.rows.last?.button?.performClick(nil)
        let list = footer.detail.map { ($0.content as? HealthLinesPopoverController)?.rows.map(\.line) }
        footer.show([])
        let closedByLines = footer.detail == nil
        window.close()

        #expect(placed.superview)
        #expect(placed.frame.width == HealthDetailSurface.width && placed.frame.minX == anchor.maxX + 8, "\(placed.frame) beside \(anchor)")
        #expect(host.isFlipped ? placed.frame.maxY == anchor.maxY : placed.frame.minY == anchor.minY, "\(placed.frame) beside \(anchor)")
        #expect(placed.radius == 8 && placed.edge == 1)
        #expect(words.contains(BannerCopy.text(of: .delivery(.syncStalled))), "\(words)")
        #expect(fonts.allSatisfy { $0.hasPrefix("Lato") }, "\(fonts)")
        #expect(popovers.isEmpty, "\(popovers)")
        #expect(closedByClick.detail && closedByClick.gone)
        #expect(list == .some(.some(lines)))
        #expect(closedByLines)
    }

    /// The recovery text and action stay legible when Mentions replaces the themed list with a neutral card.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func mentionsFooterUsesTheCardsTextAndLink(_ option: ComponentGalleryAppearance) throws {
        let native = try #require(NSAppearance(named: option.appearance))
        let appearance = DesignAppearance(native)
        let footer = HealthLinesView(actions: NoActions())
        let line = HealthLine.of(.recoveryNotSetUp, wording: Self.wording)
        let backing = FabricColor.resolved(.tabField, in: appearance)
        let expectedText = FabricColor.resolved(.bodyText, in: appearance)
        let expectedLink = FabricColor.resolved(.link, in: appearance)
        let expectedGlyph = FabricColor.resolved(.warningGlyph, in: appearance)

        footer.appearance = native
        footer.show([line], palette: .listPane)
        let home = try #require(footer.rows.first?.button as? ContentLinkButton)
        footer.show([line], palette: .mentions)
        let size = CGSize(width: 260, height: footer.contentHeight(forWidth: 260))
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: option) { _ in footer })
        let row = try #require(footer.rows.first)
        let link = try #require(row.button as? ContentLinkButton)
        var inks: (text: NSColor?, link: NSColor?) = (nil, nil)
        native.performAsCurrentDrawingAppearance {
            inks = (Self.ink(in: row.label.attributedStringValue), Self.ink(in: link.attributedTitle))
        }
        let textInk = try #require(inks.text)
        let linkInk = try #require(inks.link)
        let glyph = try #require(row.glyph as? NSImageView)
        let glyphInk = try #require(glyph.contentTintColor?.usingColorSpace(.sRGB))
        footer.show([line], palette: .listPane)
        let restored = try #require(footer.rows.first?.button as? ContentLinkButton)

        #expect(home.ink == .theme(.listText) && restored.ink == home.ink)
        #expect(link.ink == .fixed(.link))
        #expect(Self.hex(textInk) == Self.hex(expectedText.color))
        #expect(Self.hex(linkInk) == Self.hex(expectedLink.color))
        #expect(Self.hex(glyphInk) == Self.hex(expectedGlyph.color))
        let textContrast = SRGBValue(hex: UInt32(Self.hex(textInk))).contrast(with: backing)
        let linkContrast = SRGBValue(hex: UInt32(Self.hex(linkInk))).contrast(with: backing)
        #expect(textContrast >= 4.5 && linkContrast >= 4.5)
    }

    /// Skipped recovery and notification permission keep distinct remedies and a complete sidebar warning.
    @Test func skippedRecoveryFitsBesideThePermissionBanner() throws {
        let recovery = try #require(NotificationsBannerContent.of(.recoveryNotSetUp))
        let permission = try #require(NotificationsBannerContent.of(.notificationsNotAuthorized(.denied)))
        let row = HealthLineRowView(line: recovery.sidebarLine, palette: .listPane) { _ in }
        let banner = NotificationsBannerView(content: permission) {} close: {}
        let width: CGFloat = 260

        row.setFrameSize(NSSize(width: width, height: row.rowHeight(forWidth: width)))
        row.layout()
        banner.setFrameSize(NSSize(width: 900, height: NotificationsBannerView.height))
        banner.layoutSubtreeIfNeeded()
        let font = try #require(Self.font(of: row.label.attributedStringValue))
        let oneLine = NSLayoutManager().defaultLineHeight(for: font)

        #expect(recovery.sidebarLine.text == "Recovery key missing")
        #expect(row.label.stringValue == recovery.sidebarLine.text && row.label.maximumNumberOfLines == 0)
        #expect(row.label.frame.width == 202 && font.pointSize == 12.5)
        #expect(abs(row.label.frame.height - oneLine) <= 4)
        #expect(row.button?.title == "Set Up Recovery…" && row.button?.frame.minY == row.label.frame.maxY + 2)
        #expect(banner.bounds.height == 48 && banner.sentence.stringValue == "Notifications are off for Fabric.")
        #expect(permission.fix == .openNotificationPermissionSettings)
    }

    /// The recovery notice keeps both controls at full size and shows complete words at narrow window widths.
    @Test func narrowRecoveryNoticeKeepsWholeWordsAndSeparateControls() throws {
        let content = try #require(NotificationsBannerContent.of(.recoveryNotSetUp))
        let windowWidths = [760, ShellWindow.minimumSize.width]
        let railWidth = FabricMetric.railWidth

        let banners = windowWidths.map { width in
            let banner = NotificationsBannerView(content: content) {} close: {}
            banner.setFrameSize(NSSize(width: width - railWidth, height: NotificationsBannerView.height))
            banner.layoutSubtreeIfNeeded()
            return banner
        }

        for banner in banners {
            let shown = banner.sentence.stringValue
            let prefix = String(shown.dropLast())
            #expect(shown.hasSuffix("…") && !prefix.isEmpty)
            #expect(content.sentence.hasPrefix(prefix + " "))
            #expect(banner.sentence.toolTip == content.sentence)
            #expect(banner.accessibilityLabel() == content.sentence)
            #expect(banner.link.frame.maxX <= banner.close.frame.minX - 8)
            #expect(banner.link.frame.size == banner.link.intrinsicContentSize)
            #expect(banner.close.frame.size == NSSize(width: NotificationsBannerView.closeSide, height: NotificationsBannerView.closeSide))
            #expect(banner.bounds.contains(banner.link.frame) && banner.bounds.contains(banner.close.frame))
        }
    }

    /// The shell makes room for the banner as Slack's window does (`states/038`): the split view stops 4 pt above it, the
    /// banner runs from the list pane's leading edge to 4 pt before the window's trailing edge and ends 4 pt above the
    /// window's foot, or above the docked call bar while one shows; without it the split view takes the space back.
    @Test func footBannerSitsUnderTheListPaneAndTheCards() {
        let (shell, window) = FieldCoverTests.shell()
        let before = shell.split.view.frame
        let gutter = FabricMetric.cardGutter

        let banner = NSView()
        shell.footBanner = banner
        shell.view.layoutSubtreeIfNeeded()
        let shown = (banner: banner.frame, split: shell.split.view.frame)
        let bar = NSView()
        shell.dockBar = bar
        shell.view.layoutSubtreeIfNeeded()
        let withBar = (banner: banner.frame, bar: bar.frame)
        shell.dockBar = nil
        shell.footBanner = nil
        shell.view.layoutSubtreeIfNeeded()
        let after = shell.split.view.frame
        window.close()

        #expect(shown.banner.minX == before.minX && shown.banner.maxX == 1280 - gutter, "\(shown.banner)")
        #expect(shown.banner.height == 48 && shown.banner.maxY == 800 - gutter, "\(shown.banner)")
        #expect(shown.split.maxY == shown.banner.minY - gutter, "\(shown.split) over \(shown.banner)")
        #expect(withBar.banner.maxY == withBar.bar.minY - gutter, "\(withBar)")
        #expect(after == before)
    }

    /// Closing the last banner eases it out under the window's foot while the split view grows into its room (B-98):
    /// halfway through, the split view's foot and the banner have both moved part of the way, the banner keeps its height
    /// and stays in the field; at the end the banner is gone and the split view has the whole room, as before it showed.
    @Test func closingTheLastFootBannerMovesTheSplitWithIt() throws {
        let (shell, window) = FieldCoverTests.shell()
        let before = shell.split.view.frame
        shell.footBandExitAnimates = true
        let banner = NSView()
        shell.footBanner = banner
        shell.view.layoutSubtreeIfNeeded()
        let shown = (banner: banner.frame, split: shell.split.view.frame)

        shell.footBanner = nil
        let start = try #require(shell.footBandExitStart)
        shell.advanceFootBandExit(at: start + ShellRootController.footBandExitDuration / 2)
        let halfway = (banner: banner.frame, split: shell.split.view.frame, inField: banner.isDescendant(of: shell.view), reveal: shell.footBandReveal)
        shell.advanceFootBandExit(at: start + ShellRootController.footBandExitDuration)
        shell.view.layoutSubtreeIfNeeded()
        let after = (split: shell.split.view.frame, inField: banner.isDescendant(of: shell.view), running: shell.footBandExitStart != nil)
        window.close()

        #expect(halfway.inField && halfway.reveal > 0 && halfway.reveal < 1)
        #expect(halfway.split.maxY > shown.split.maxY && halfway.split.maxY < before.maxY, "\(halfway.split)")
        #expect(halfway.banner.minY > shown.banner.minY && halfway.banner.height == shown.banner.height, "\(halfway.banner)")
        #expect(abs(halfway.banner.minY - halfway.split.maxY - FabricMetric.cardGutter) < 0.001, "\(halfway)")
        #expect(!after.inField && !after.running && after.split == before)
    }

    /// The font of `text`'s first character.
    static func font(of text: NSAttributedString) -> NSFont? {
        text.length == 0 ? nil : text.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont
    }

    /// The first character's resolved ink.
    private static func ink(in text: NSAttributedString) -> NSColor? {
        (try? AttributedString(text, including: \.appKit))?.runs.first?.appKit.foregroundColor?.usingColorSpace(.sRGB)
    }

    /// The underline of `text`'s first run.
    static func underline(of text: NSAttributedString) -> NSUnderlineStyle? {
        (try? AttributedString(text, including: \.appKit))?.runs.first?.underlineStyle
    }

    /// The words of every label under `view`.
    static func texts(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }

    /// The font names of every label under `view`.
    static func fonts(in view: NSView) -> [String] {
        ((view as? NSTextField)?.font.map { [$0.fontName] } ?? []) + view.subviews.flatMap { fonts(in: $0) }
    }

    /// The class names of `view` and every view under it.
    static func classes(in view: NSView) -> [String] {
        [String(describing: type(of: view))] + view.subviews.flatMap { classes(in: $0) }
    }

    /// `colour` as 0xRRGGBB.
    static func hex(_ colour: NSColor) -> Int {
        (Int((colour.redComponent * 255).rounded()) << 16) | (Int((colour.greenComponent * 255).rounded()) << 8) | Int((colour.blueComponent * 255).rounded())
    }
}

/// Banner actions that do nothing.
private struct NoActions: BannerActions {
    func perform(_ button: BannerButton) {}
}
