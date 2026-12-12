import AppKit
import FabricComponents
import FabricE2EE
import FabricPresentation
@testable import FabricUI
import Foundation
import SwiftUI
import Testing

/// Increase Contrast over every custom role the components draw (2.9.9: marks, presence, the count tile, small outlined
/// buttons, sheet tabs and content cards, skeletons, C69's edges), the gallery's selected pill with its 1 pt edge, the
/// transcript's skeleton (3.31.2) and C69's radio group, field row, button row and slider row, over the production
/// view classes.
@MainActor
@Suite
struct IncreaseContrastAndPrefsRowTests {
    /// 2.9.9 ("every custom role takes its increased-contrast value"): laid out in each Increase Contrast appearance, the
    /// gallery's count and mention pills, typing dots, presence marks, count tile edge, small outlined buttons, tab
    /// underlines, content card edge and separators and every skeleton record their role's increased-contrast value.
    @Test(arguments: [DesignAppearance.highContrastLight, .highContrastDark])
    func increasedContrastRendersTakeEveryRolesIncreasedValue(in appearance: DesignAppearance) throws {
        // Arrange
        let probes = ContrastProbe.all(in: appearance)

        // Act
        var recorded: [String: [String]] = [:]
        for sheet in Set(probes.map(\.sheet)) {
            let sidecar = try GalleryRenderer.sidecar(of: sheet, appearance: appearance)
            for cell in sidecar.cells {
                for view in cell.views {
                    recorded["\(sheet.rawValue) \(cell.state) \(view.className)", default: []] += view.colours
                }
            }
        }

        // Assert
        for probe in probes {
            let expected = probe.property + " " + ComponentGalleryTests.hex(FabricColor.resolved(probe.role, in: appearance))
            let standard = probe.property + " " + ComponentGalleryTests.hex(FabricColor.resolved(probe.role, in: appearance.isDark ? .dark : .light))
            let colours = recorded["\(probe.sheet.rawValue) \(probe.state) \(probe.className)"] ?? []
            #expect(expected != standard, "\(probe): the role has no increased-contrast value of its own")
            #expect(colours.contains(expected), "\(probe): \(colours)")
        }
    }

    /// 2.9.9's selected row: in the gallery's light Increase Contrast render the selected pill's stand-in (#FFFFFF)
    /// draws its 1 pt `listSelectedEdge` (#2A0F2D) inside its edge, so it stands apart from the white sheet; at
    /// standard contrast the stand-in has no edge.
    @Test func gallerySelectedPillDrawsItsEdgeUnderIncreaseContrast() throws {
        // Arrange
        let appearances: [DesignAppearance] = [.highContrastLight, .light]

        // Act
        let edges = try appearances.map { appearance in
            let drawing = try GalleryRenderer.draw(.marks, appearance: appearance, band: try #require(GalleryBand(index: 0)))
            let cell = try #require(drawing.sidecar.cells.first { $0.state == "selected-pill-4" })
            let grid = try PixelGrid(drawing.bitmap)
            let point = CGPoint(x: cell.frame.x - drawing.region.minX + 0.25, y: cell.frame.y - drawing.region.minY + cell.frame.height / 2)
            return grid.colour(atPoint: point)
        }

        // Assert
        let edge = FabricColor.resolved(ThemeColourRole.listSelectedEdge, in: .highContrastLight)
        let pill = GalleryBackground.listSelected.colour(in: .light)
        #expect(edges[0].deltaE(to: edge) < 2, "#\(String(edges[0].hex, radix: 16))")
        #expect(edges[1].deltaE(to: pill) < 2, "#\(String(edges[1].hex, radix: 16))")
    }

    /// C69 and 3.24 under Increase Contrast: the list card's edge, the key cap's edge, the example card's edge and the
    /// section hairline draw the increased-contrast `hairline` (#2D1437 30 percent in light, white 26 in dark) over
    /// what lies under them (the card; the key cap's `reactionFill` on it), not the standard 11 percent.
    @Test(arguments: PrefsEdge.allCases)
    func preferencesEdgesTakeTheIncreasedContrastHairline(of edge: PrefsEdge) throws {
        // Arrange
        let appearances: [DesignAppearance] = [.highContrastLight, .highContrastDark]

        // Act
        let drawn = try appearances.map { appearance in try edge.drawnEdge(in: appearance) }

        // Assert
        for (appearance, colour) in zip(appearances, drawn) {
            let under = edge.underlay(in: appearance)
            let expected = FabricColor.resolved(.hairline, in: appearance).over(under)
            let standard = FabricColor.resolved(.hairline, in: appearance.isDark ? .dark : .light).over(under)
            #expect(colour.deltaE(to: expected) < 2, "\(edge) in \(appearance): #\(String(colour.hex, radix: 16)), expected #\(String(expected.hex, radix: 16))")
            #expect(colour.deltaE(to: standard) > 2, "\(edge) in \(appearance) draws the standard hairline")
        }
    }

    /// 3.31.2's transcript skeleton: 32 pt blocks at C28's radius at the message margin, 8 pt bars from the text column
    /// (x 64, Slack's) 10 pt apart, three of 210, 420 and 560 pt then two of 210 and 420, rows 20 pt apart.
    @Test func transcriptSkeletonIsThirtyTwoPointBlocksWithBarsOf210420And560() {
        // Arrange
        let rows = 2

        // Act
        let shapes = SkeletonView.transcriptRows(count: rows)

        // Assert
        #expect(shapes.map(\.frame) == [
            CGRect(x: 20, y: 0, width: 32, height: 32), CGRect(x: 64, y: 0, width: 210, height: 8), CGRect(x: 64, y: 18, width: 420, height: 8),
            CGRect(x: 64, y: 36, width: 560, height: 8), CGRect(x: 20, y: 64, width: 32, height: 32), CGRect(x: 64, y: 64, width: 210, height: 8),
            CGRect(x: 64, y: 82, width: 420, height: 8),
        ], "\(shapes.map(\.frame))")
        #expect(shapes.map(\.radius) == [FabricMetric.avatarRadius(side: 32), 4, 4, 4, FabricMetric.avatarRadius(side: 32), 4, 4])
        #expect(SkeletonView.transcriptHeight(count: rows) == 96)
    }

    /// 3.31.2's "fading toward the bottom": a transcript skeleton's shapes start at full opacity and fall row by row to
    /// the floor at the bottom; the list's and rail's skeletons do not fade.
    @Test func transcriptSkeletonFadesTowardTheBottom() {
        // Arrange
        let height = SkeletonView.transcriptHeight(count: 4)
        let frame = CGRect(x: 0, y: 0, width: 648, height: height)

        // Act
        let fading = SkeletonView(shapes: SkeletonView.transcriptRows(count: 4), surface: .card, fade: .towardBottom, label: "Loading", frame: frame)
        let even = SkeletonView(shapes: SkeletonView.transcriptRows(count: 4), surface: .card, label: "Loading", frame: frame)

        // Assert
        let blocks = fading.shapeLayers.filter { $0.frame.width == 32 }.map(\.opacity)
        #expect(blocks.count == 4 && blocks[0] == 1, "\(blocks)")
        #expect(zip(blocks, blocks.dropFirst()).allSatisfy { $0 > $1 }, "\(blocks)")
        #expect(blocks.allSatisfy { $0 >= SkeletonFade.towardBottomFloor }, "\(blocks)")
        #expect(even.shapeLayers.allSatisfy { $0.opacity == 1 })
    }

    /// C69's field row: Return or loss of focus stores the typed text and asks for one write; a field left unchanged
    /// writes nothing; Escape shows the stored value again; a value set from outside (a failed write's restore) replaces
    /// what the field shows.
    @Test func fieldRowCommitsOnReturnAndRevertsOnEscape() {
        // Arrange
        var draft = PrefsFieldDraft(stored: "Noor Haddad")

        // Act
        let unchanged = draft.commit()
        draft.text = "Noor H."
        let written = draft.commit()
        draft.text = "Noor"
        draft.revert()
        let afterEscape = draft.text
        draft.text = "N"
        draft.storedChanged(to: "Noor Haddad")

        // Assert
        #expect(unchanged == nil)
        #expect(written == "Noor H.")
        #expect(afterEscape == "Noor H.")
        #expect(draft.text == "Noor Haddad" && draft.stored == "Noor Haddad")
    }

    /// C69's radio group: one `NSButton` radio per choice drawing Slack's 13 pt radio and no title of its own, titled for
    /// VoiceOver, the chosen one on and the rest off, the radios 26 pt apart as Slack's (`preferences/040`).
    @Test func radioGroupDrawsOneSlackRadioPerChoiceTwentySixPointsApart() throws {
        // Arrange
        let group = PrefsRadioGroup(options: [PrefsRadioOption("Compact"), PrefsRadioOption("Standard"), PrefsRadioOption("Roomy")], selection: .constant(1))

        // Act
        let hosted = Self.host(group, in: .light)
        let host = hosted.view
        let radios = Self.descendants(of: host).compactMap { $0 as? NSButton }.sorted { host.convert($0.bounds, from: $0).minY < host.convert($1.bounds, from: $1).minY }
        let frames = radios.map { host.convert($0.bounds, from: $0) }
        hosted.window.close()

        // Assert
        try #require(radios.count == 3)
        #expect(radios.map { $0.accessibilityLabel() } == ["Compact", "Standard", "Roomy"] && radios.allSatisfy(\.title.isEmpty))
        #expect(radios.map(\.state) == [.off, .on, .off])
        #expect(
            radios.allSatisfy { $0.image?.size == NSSize(width: 13, height: 13) && $0.alternateImage?.size == NSSize(width: 13, height: 13) },
            "\(radios.map { "\($0.imagePosition.rawValue) \(String(describing: $0.image?.size)) \(String(describing: $0.alternateImage?.size))" })")
        #expect(frames.allSatisfy { abs($0.width - PrefsChoiceMark.side) < 0.5 && abs($0.height - PrefsChoiceMark.side) < 0.5 }, "\(frames)")
        for (upper, lower) in zip(frames, frames.dropFirst()) {
            #expect(abs(lower.minY - upper.minY - 26) < 0.5, "\(upper) then \(lower)")
        }
    }

    /// C69's checkbox rows: Slack's 13 pt checkbox, rows 26 pt apart, and a help line under a title in 15 pt
    /// `prefsDescriptionText`, as Slack's "Includes external people…" (`preferences/057`); the checked mark fills with
    /// `checkboxChecked`, the same blue as Preferences' native checkbox.
    @Test func checkboxRowsAreSlacksMarksTwentySixPointsApart() throws {
        // Arrange
        let rows = VStack(alignment: .leading, spacing: 0) {
            PrefsCheckboxRow("Desktop notifications", isOn: .constant(true))
            PrefsCheckboxRow("Mobile notifications", isOn: .constant(false))
        }
        let mark = PrefsChoiceMark.image(.checkbox, on: true, contrast: .standard)

        // Act
        let hosted = Self.host(rows, in: .light)
        let host = hosted.view
        let boxes = Self.descendants(of: host).compactMap { $0 as? NSButton }.sorted { host.convert($0.bounds, from: $0).minY < host.convert($1.bounds, from: $1).minY }
        let frames = boxes.map { host.convert($0.bounds, from: $0) }
        hosted.window.close()
        let corner = Self.pixel(of: mark, at: CGPoint(x: 6.5, y: 1.5), in: .light)

        // Assert
        try #require(boxes.count == 2)
        #expect(boxes.map(\.state) == [.on, .off])
        #expect(boxes.map { $0.accessibilityLabel() } == ["Desktop notifications", "Mobile notifications"] && boxes.allSatisfy(\.title.isEmpty))
        #expect(abs(frames[1].minY - frames[0].minY - PrefsCheckboxRow.pitch) < 0.5, "\(frames)")
        #expect(PrefsCheckboxRow.helpColour(enabled: true) == .fixed(.metaText))
        #expect(corner.map { Self.near($0, FabricColor.resolved(.checkboxChecked, in: .light).hex) } == true, "\(String(describing: corner))")
    }

    /// Whether two `0xRRGGBB` colours are within 40 levels in each channel: a colour space's rounding apart, never the
    /// system accent's blue apart from Slack's magenta.
    static func near(_ one: UInt32, _ other: UInt32) -> Bool {
        [16, 8, 0].allSatisfy { shift in abs(Int((one >> UInt32(shift)) & 0xFF) - Int((other >> UInt32(shift)) & 0xFF)) <= 40 }
    }

    /// The colour of `image`'s pixel at `point` (points from the top left) as an image view draws it in `appearance`,
    /// as `0xRRGGBB`; nil when the view cannot be cached.
    static func pixel(of image: NSImage, at point: CGPoint, in appearance: DesignAppearance) -> UInt32? {
        let view = NSImageView(image: image)
        view.frame = NSRect(origin: .zero, size: image.size)
        view.appearance = appearance.appearance
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / image.size.width
        guard let colour = bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB) else {
            return nil
        }
        return FabricColor.components(of: colour, in: appearance).hex
    }

    /// `textSizeIsSlacksSelect` (3.24.9, [D36]): the text size row is Slack's select (`PrefsSelectButton`) over the
    /// seven steps of `TranscriptScale`, each named by its body size with the default marked, on the bound step; it
    /// holds no system slider. Choosing an item sets the step.
    @Test func textSizeIsSlacksSelect() throws {
        // Arrange
        var chosen = TranscriptScale.size17
        let row = PrefsTextSizeRow("Text size", scale: Binding(get: { chosen }, set: { chosen = $0 }), itemTitle: LocalPaneCopy.step)

        // Act
        let hosted = Self.host(row, in: .light)
        let views = Self.descendants(of: hosted.view)
        let select = try #require(views.compactMap { $0 as? PrefsSelectButton }.first)
        let titles = select.itemTitles
        let shown = select.indexOfSelectedItem
        select.selectItem(at: TranscriptScale.size21.rawValue)
        select.sendAction(select.action, to: select.target)
        hosted.window.close()

        // Assert
        #expect(!views.contains { $0 is NSSlider })
        #expect(titles == ["11 pt", "12 pt", "13 pt", "15 pt (default)", "17 pt", "21 pt", "30 pt"])
        #expect(shown == TranscriptScale.size17.rawValue)
        #expect(chosen == .size21)
    }

    /// `settingsSpinnerIsSlacks` (C69, `search/030`): a running row of the encryption section shows Slack's spinner, an
    /// open `spinnerArc` arc of three fifths of a turn 16 pt across, and never the system's spinner; it turns with a Core
    /// Animation turn a render never draws, and stands still under Reduce Motion.
    @Test func settingsSpinnerIsSlacks() throws {
        // Arrange
        let overview = SecurityOverview(
            identity: .noIdentity, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [], identityPublishing: .publishing)
        let card = EncryptionGroupRow(PrivacyCopy.thisMac, content: EncryptionRows.thisMac(overview), toggle: { _ in }, availability: { _ in .offered }) { _ in }

        // Act
        let hosted = Self.host(card.frame(width: 496), in: .light)
        let views = Self.descendants(of: hosted.view)
        let spinner = try #require(views.compactMap { $0 as? SlackSpinnerView }.first)
        spinner.layout()
        let turning = spinner.arc.animation(forKey: SlackSpinnerView.turnKey) != nil
        spinner.turns = false
        let stillUnderReduceMotion = spinner.arc.animation(forKey: SlackSpinnerView.turnKey) == nil
        let box = spinner.arc.path?.boundingBoxOfPath ?? .zero
        let stroke = spinner.arc.strokeColor.flatMap { NSColor(cgColor: $0) }.map { FabricColor.components(of: $0, in: .light).hex }
        hosted.window.close()

        // Assert
        #expect(!views.contains { $0 is NSProgressIndicator })
        #expect(spinner.intrinsicContentSize == NSSize(width: 16, height: 16))
        #expect(turning == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        #expect(stillUnderReduceMotion)
        #expect(box.width < 12 && abs(box.height - 14) < 0.1, "an open arc, not a ring: \(box)")
        #expect(stroke == FabricColor.resolved(.spinnerArc, in: .light).hex, "\(String(describing: stroke))")
    }

    /// C69's button row: Slack's Preferences buttons (`preferences/045`) at their natural width, 8 pt apart: the row is
    /// as wide as its two buttons alone plus 8, never full width, and as tall as one 36 pt button plus the row's 10 pt
    /// under it.
    @Test func buttonRowSetsSlacksButtonsEightPointsApart() {
        // Arrange
        let titles = ["Export Keys…", "Import Keys…"]

        // Act
        let row = Self.host(PrefsButtonRow(titles.map { PrefsButton($0) {} }), in: .light)
        let alone = titles.map { title in Self.host(Button(title) {}.buttonStyle(PrefsButtonStyle()).fixedSize(), in: .light) }
        let rowSize = row.view.fittingSize
        let sizes = alone.map(\.view.fittingSize)
        ([row] + alone).forEach { $0.window.close() }

        // Assert
        #expect(abs(rowSize.width - (sizes[0].width + sizes[1].width + 8)) < 0.5, "\(rowSize) from \(sizes)")
        #expect(abs(rowSize.height - (PrefsButtonStyle.height + 10)) < 0.5, "\(rowSize) from \(sizes)")
        #expect(sizes.allSatisfy { abs($0.height - PrefsButtonStyle.height) < 0.5 }, "\(sizes)")
    }

    /// C69's banner row: a C37 banner card as wide as the measure and as tall as its words need there, made in the
    /// row's contrast, 12 pt above the section's next row. Made in a dark window and moved to a light one, as a live
    /// appearance change moves it, its title takes `listButtonText` of the appearance it now draws in.
    @Test func bannerRowIsABannerCardAsWideAsTheMeasure() throws {
        // Arrange
        let text = BannerText(title: "Your session ended", body: "Sign in again to change these settings.")
        let probe = BannerCardView(
            kind: .warning, text: text, actions: [StateAction(title: "Sign In Again") {}], close: nil,
            contrast: .increased, appearance: .highContrastLight, settings: true)
        let made = Self.host(PrefsBannerRow(kind: .warning, text: text, action: StateAction(title: "Sign In Again") {}), in: .highContrastDark)

        // Act
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.highContrastLight.appearance
        made.window.contentView = nil
        window.contentView = made.view
        window.layoutIfNeeded()
        made.view.layoutSubtreeIfNeeded()
        let banner = try #require(Self.descendants(of: made.view).compactMap { $0 as? BannerCardView }.first)
        banner.layoutSubtreeIfNeeded()
        let size = banner.frame.size
        let rowHeight = made.view.fittingSize.height
        let title = try AttributedString(banner.titleLabel.attributedStringValue, including: \.appKit)
        let titleColour = title.runs.first?.appKit.foregroundColor
        made.window.close()
        window.close()

        // Assert
        #expect(size.width == PreferencesRows.measure)
        #expect(abs(size.height - probe.height(forWidth: PreferencesRows.measure)) < 0.5, "\(size)")
        #expect(abs(rowHeight - size.height - 12) < 0.5, "row \(rowHeight), banner \(size.height)")
        #expect(banner.contrast == .increased && banner.buttons.map(\.title) == ["Sign In Again"])
        let titleValue = titleColour.map { FabricColor.components(of: $0, in: .highContrastLight) }
        #expect(titleValue == FabricColor.resolved(.listButtonText, in: .highContrastLight), "\(String(describing: titleValue))")
    }

    /// `view` hosted in a borderless window that is never shown, in `appearance` and its contrast, laid out at its
    /// fitting size; the caller closes the window.
    static func host<V: View>(_ view: V, in appearance: DesignAppearance) -> HostedRow {
        let host = NSHostingView(rootView: view.environment(\.fabricContrast, ContrastSetting(appearance)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        return HostedRow(view: host, window: window)
    }

    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

/// A row hosted in its window.
@MainActor
struct HostedRow {
    /// The hosting view.
    let view: NSView
    /// The window holding it, never shown.
    let window: NSWindow
}

/// One colour a gallery view must record under Increase Contrast: the view of `className` in cell `state` of `sheet`
/// records `property` in `role`'s value.
struct ContrastProbe: CustomStringConvertible {
    /// The sheet.
    let sheet: GallerySheet
    /// The cell.
    let state: String
    /// The view's class.
    let className: String
    /// The layer property ("background", "fill", "stroke").
    let property: String
    /// The role.
    let role: PaintRole

    /// The probe as a failure names it.
    var description: String {
        "\(sheet.rawValue) \(state) \(className) \(property) \(role.name)"
    }

    /// The probes of `appearance`: the selected-inactive pill only in dark, where its role has its own increased value.
    static func all(in appearance: DesignAppearance) -> [ContrastProbe] {
        var probes = [
            ContrastProbe(sheet: .marks, state: "pill-1", className: "CountPillView", property: "background", role: .theme(.listCountPill)),
            ContrastProbe(sheet: .marks, state: "mention-3", className: "CountPillView", property: "background", role: .theme(.listCountPill)),
            ContrastProbe(sheet: .marks, state: "icon-only-mention", className: "CountPillView", property: "background", role: .theme(.listCountPill)),
            ContrastProbe(sheet: .marks, state: "typing", className: "TypingDotsView", property: "background", role: .theme(.listMeta)),
            ContrastProbe(sheet: .avatars, state: "presence-online-card", className: "AvatarView", property: "fill", role: .fixed(.presenceOnline)),
            ContrastProbe(sheet: .avatars, state: "presence-online-listPane", className: "AvatarView", property: "fill", role: .theme(.listPresence)),
            ContrastProbe(sheet: .avatarGroups, state: "count-tile-3", className: "CountTileView", property: "stroke", role: .theme(.listTileEdge)),
            ContrastProbe(sheet: .localNotices, state: "identityChange", className: "ContentButton", property: "stroke", role: .fixed(.controlEdge)),
            ContrastProbe(sheet: .inlineErrorLine, state: "retry-beside", className: "ContentButton", property: "stroke", role: .fixed(.controlEdge)),
            ContrastProbe(sheet: .sheets, state: "tabs", className: "SheetTabsView", property: "background", role: .theme(.tabUnderline)),
            ContrastProbe(sheet: .sheets, state: "tabs-not-key", className: "SheetTabsView", property: "background", role: .fixed(.tabUnderlineNotKey)),
            ContrastProbe(sheet: .sheets, state: "content-card", className: "ContentCardView", property: "stroke", role: .fixed(.hairline)),
            ContrastProbe(sheet: .sheets, state: "content-card", className: "ContentCardView", property: "background", role: .fixed(.hairline)),
            ContrastProbe(sheet: .states, state: "skeleton-card", className: "SkeletonView", property: "background", role: .fixed(.skeleton)),
            ContrastProbe(sheet: .states, state: "skeleton-list", className: "SkeletonView", property: "background", role: .theme(.listSkeleton)),
            ContrastProbe(sheet: .states, state: "skeleton-rail", className: "SkeletonView", property: "background", role: .theme(.railSkeleton)),
        ]
        if appearance.isDark {
            probes.append(
                ContrastProbe(sheet: .marks, state: "selected-inactive-pill", className: "CountPillView", property: "background", role: .theme(.listSelectedInactiveText)))
        }
        return probes
    }
}

/// The edges of C69's rows that take `hairline`, each drawn alone on the card.
enum PrefsEdge: CaseIterable, CustomTestStringConvertible {
    /// The list card's 1 pt edge.
    case listCard
    /// The key cap's 1 pt edge.
    case keyCap
    /// The example card's 1 pt edge.
    case exampleCard
    /// The hairline between sections.
    case sectionDivider

    /// The edge as test reports name it.
    var testDescription: String {
        "\(self)"
    }

    /// What the edge is drawn over in `appearance`: the card, and for the key cap its `reactionFill` on the card.
    @MainActor
    func underlay(in appearance: DesignAppearance) -> SRGBValue {
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        return self == .keyCap ? FabricColor.resolved(.reactionFill, in: appearance).over(card) : card
    }

    /// The colour drawn on the edge in `appearance`: the row hosted 4 pt inside an opaque `cardBackground`, sampled on
    /// its leading edge's first pixel column halfway down (the divider: on its line, halfway across).
    @MainActor
    func drawnEdge(in appearance: DesignAppearance) throws -> SRGBValue {
        let card = Color(nsColor: FabricColor.resolved(.cardBackground, in: appearance).color)
        let hosted: HostedRow
        switch self {
        case .listCard: hosted = IncreaseContrastAndPrefsRowTests.host(PrefsListSection("Blocked people", list: PrefsList(items: [PrefsListItem(.text("Ben Ortiz"))], empty: "")) {}.frame(width: 300).padding(4).background(card), in: appearance)
        case .keyCap: hosted = IncreaseContrastAndPrefsRowTests.host(PrefsKeyCap("⌘K").padding(4).background(card), in: appearance)
        case .exampleCard: hosted = IncreaseContrastAndPrefsRowTests.host(PrefsExampleCard("Here's an example:") { Color.clear.frame(width: 260, height: 40) }.padding(4).background(card), in: appearance)
        case .sectionDivider: hosted = IncreaseContrastAndPrefsRowTests.host(PrefsSectionDivider().frame(width: 300).padding(4).background(card), in: appearance)
        }
        defer { hosted.window.close() }
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: hosted.view))
        let size = hosted.view.bounds.size
        switch self {
        case .listCard: return grid.colour(atPoint: CGPoint(x: size.width / 2, y: size.height - 4 - 0.25))
        case .keyCap: return grid.colour(atPoint: CGPoint(x: 4.25, y: size.height / 2))
        case .exampleCard: return grid.colour(atPoint: CGPoint(x: 4.25, y: size.height - 4 - 10 - 20))
        case .sectionDivider: return grid.colour(atPoint: CGPoint(x: size.width / 2, y: 4 + PrefsSectionDivider.spacing + 0.25))
        }
    }
}
