import AppKit
import FabricComponents
import Testing

/// C36's rows and overflow disclosure under all four appearances.
@MainActor
struct StatusLineGalleryTests {
    /// Every visible combination of symbol, remedy, dismiss, and progress.
    enum Variant: CaseIterable, Sendable {
        /// A passive connection line.
        case offline
        /// A passive server line.
        case weather
        /// A waiting line with no determinate work.
        case waiting
        /// A remedy that stacks below the sentence in a narrow pane.
        case action
        /// A remedy with a separately focused dismiss button.
        case dismissible
        /// A measured transfer.
        case progress
        /// The disclosure in the final visible sidebar slot.
        case overflow

        /// Copy passed in by the host.
        var sentence: String {
            switch self {
            case .offline: "Offline · Will reconnect"
            case .weather: "Can't reach example.org"
            case .waiting: "Your server is preparing your messages…"
            case .action: "Notifications pause while the app is closed"
            case .dismissible: "This Mac isn't verified"
            case .progress: "Updating your messages… 42%"
            case .overflow: "2 more…"
            }
        }

        /// The action/title supplied by the host when supported.
        var actionTitle: String? {
            switch self {
            case .action: "Open Login Items…"
            case .dismissible: "Verify This Mac…"
            case .overflow: sentence
            default: nil
            }
        }

        /// The native symbol to draw. Waiting variants use a native progress indicator.
        var symbolName: String? {
            switch self {
            case .offline: "wifi.slash"
            case .weather: "exclamationmark.triangle"
            case .action, .dismissible: "exclamationmark.triangle.fill"
            case .overflow: "ellipsis.circle"
            case .waiting, .progress: nil
            }
        }
    }

    /// Both surfaces exercise the same measured row using their own resolved palette.
    enum Surface: CaseIterable, Sendable {
        /// List pane.
        case sidebar
        /// Detail card.
        case detailCard
    }

    /// One palette in one native appearance.
    struct Placement: Sendable {
        /// The native appearance and contrast variant.
        let appearance: ComponentGalleryAppearance
        /// Which surface supplies colours.
        let surface: Surface

        /// The list pane and overflow card have distinct palettes.
        nonisolated static let all = ComponentGalleryAppearance.allCases.flatMap { appearance in
            Surface.allCases.map { Placement(appearance: appearance, surface: $0) }
        }
    }

    /// Height and placement must agree after resizing, including the stacked remedy and reserved dismiss target.
    @Test(arguments: Variant.allCases, Placement.all)
    func galleryKeepsAllContentInsideTheReservedRow(_ variant: Variant, _ placement: Placement) throws {
        // Arrange
        let fixture = Self.fixture(variant, placement)
        let row = fixture.row
        let widths: [CGFloat] = [600, 200, 260, 600]

        // Act
        let frames = try widths.map { width in
            let size = NSSize(width: width, height: row.rowHeight(forWidth: width))
            let render = try #require(ComponentGallery.bitmap(size: size, appearance: placement.appearance) { _ in row })
            return (bounds: row.bounds, glyph: row.glyph.frame, label: row.label.frame, action: row.button?.frame,
                    close: fixture.close?.frame, renderedHeight: render.pixelsHigh)
        }

        // Assert
        #expect(frames.first?.bounds == frames.last?.bounds && frames.first?.glyph == frames.last?.glyph)
        #expect(frames.first?.label == frames.last?.label && frames.first?.action == frames.last?.action)
        #expect(row.accessibilityRole() == .group && row.accessibilityLabel() == (variant == .overflow ? "2 more" : variant.sentence))
        #expect(row.label.isHidden == (variant == .overflow))
        #expect(!row.glyph.isAccessibilityElement() && !row.label.isAccessibilityElement())
        #expect(row.button?.title == variant.actionTitle)
        #expect(row.accessibilityCustomActions()?.map(\.name) == (variant == .dismissible ? ["Dismiss"] : nil))
        for frame in frames {
            #expect(frame.renderedHeight == Int(frame.bounds.height * 2))
            #expect(frame.bounds.contains(frame.label) && frame.bounds.contains(frame.glyph))
            #expect(frame.label.minX == 42)
            if let action = frame.action {
                #expect(frame.bounds.contains(action))
                if variant == .overflow {
                    #expect(action.minX == 42 && frame.bounds.height == 28)
                } else {
                    #expect(!frame.label.intersects(action))
                    if frame.bounds.width == 200 {
                        #expect(action.minY == frame.label.maxY + 2)
                        #expect(action.maxY + 7 == frame.bounds.height)
                    } else if frame.bounds.width == 600 {
                        // The action ends where the close's corner begins (N28L-3), or at the trailing inset.
                        #expect(action.maxX == frame.bounds.maxX - 16 - (frame.close == nil ? 0 : 16 + 4))
                    }
                }
                if let close = frame.close {
                    #expect(frame.bounds.contains(close) && close.size == CGSize(width: 16, height: 16))
                    #expect(action.maxX + 4 <= close.minX && close.maxX == frame.bounds.maxX - 16 && !frame.label.intersects(close))
                }
            }
        }
        if variant == .progress {
            #expect(frames.allSatisfy { $0.bounds.height == 36 })
            let width = try #require(row.barTrackWidth)
            let fill = try #require(row.barFillWidth)
            #expect(abs(fill - width * 0.42) <= 1)
            #expect(row.bar?.track.layer?.backgroundColor == Self.colours(placement).track.cgColor)
            #expect(row.bar?.fill.layer?.backgroundColor == Self.colours(placement).progress.cgColor)
        } else {
            #expect(frames.first?.bounds.height == 28)
            #expect(row.barFillWidth == nil)
        }
        if let spinner = row.glyph as? WaitingSpinner {
            #expect(variant == .waiting || variant == .progress)
            #expect(!spinner.isSpinning && spinner.isDisplayedWhenStopped)
        } else {
            #expect(variant != .waiting && variant != .progress)
            #expect((row.glyph as? NSImageView)?.image != nil)
        }
    }

    /// The same mounted bar updates at a fraction and percentage boundary without changing its measure.
    @Test(arguments: Placement.all)
    func progressAdvancesInPlace(_ placement: Placement) throws {
        // Arrange
        let row = Self.fixture(.progress, placement).row
        let size = CGSize(width: 320, height: row.rowHeight(forWidth: 320))
        let initial = try #require(ComponentGallery.bitmap(size: size, appearance: placement.appearance) { _ in row })
        let track = try #require(row.barTrackWidth)
        let label = row.label

        // Act
        row.updateProgress(0.421, text: "Updating your messages… 42%")
        row.layoutSubtreeIfNeeded()
        let subpercent = row.barFillWidth
        row.updateProgress(0.439, text: "Updating your messages… 43%")
        let updated = try #require(ComponentGallery.bitmap(size: size, appearance: placement.appearance) { _ in row })

        // Assert
        #expect(initial.pixelsHigh == updated.pixelsHigh)
        #expect(row.label === label && row.accessibilityLabel() == "Updating your messages… 43%")
        #expect(row.barFillWidth == (track * 0.439).rounded())
        #expect(subpercent == (track * 0.421).rounded())
    }

    /// Dismiss shows at rest and under focus and pointer alike (N28L-3), without moving the remedy. VoiceOver uses the same
    /// dismiss callback.
    @Test func dismissAndRemedyKeepTheirSeparateActions() throws {
        // Arrange
        var pressed: [String] = []
        let placement = Placement(appearance: .light, surface: .sidebar)
        let fixture = Self.fixture(.dismissible, placement, action: { pressed.append("fix") }, dismiss: { pressed.append("dismiss") })
        let row = fixture.row
        let size = CGSize(width: 200, height: row.rowHeight(forWidth: 200))
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: placement.appearance) { _ in row })
        let atRest = fixture.close?.frame
        let shownAtRest = row.showsDismiss
        let ax = try #require(row.accessibilityCustomActions()?.first)

        // Act
        row.setDismissFocused(true)
        let focused = row.showsDismiss
        row.setDismissFocused(false)
        let blurred = row.showsDismiss
        row.setHovered(true)
        let hovered = row.showsDismiss
        row.button?.performClick(nil)
        fixture.close?.performClick(nil)
        _ = ax.handler?()
        row.setHovered(false)

        // Assert
        #expect(shownAtRest && focused && blurred && hovered && row.showsDismiss)
        #expect(fixture.close?.frame == atRest)
        #expect(pressed == ["fix", "dismiss", "dismiss"])
    }

    /// The recovery consequence fits two lines while longer localized copy can move the remedy down.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func recoveryKeepsTheWholeConsequenceAtSidebarWidth(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let compact = "No recovery key. Losing devices risks losing encrypted messages."
        let longer = "Kein Wiederherstellungsschlüssel. Wenn du deine Geräte verlierst, kannst du auch deine verschlüsselten Nachrichten verlieren."
        let width: CGFloat = 260
        let font = NSFont.systemFont(ofSize: 12.5)
        let oneLine = NSLayoutManager().defaultLineHeight(for: font)
        let palette = Self.colours(Placement(appearance: appearance, surface: .sidebar))

        // Act
        let results = try [compact, longer].map { sentence in
            let button = NSButton(title: "Set Up Recovery…", target: nil, action: nil)
            let row = StatusLineView(
                text: sentence, glyph: .waiting, attributes: [.font: font], font: font, wrapsFullText: true,
                button: button, look: { _ in palette }, reducesMotion: { true })
            let size = CGSize(width: width, height: row.rowHeight(forWidth: width))
            _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
            return (row: row, button: button, sentence: sentence)
        }

        // Assert
        let short = results[0].row
        let translated = results[1].row
        #expect(font.pointSize == 12.5)
        #expect(short.label.frame.width == 202)
        #expect(short.label.frame.height > oneLine && short.label.frame.height <= 2 * oneLine + 4)
        #expect(translated.label.frame.height > short.label.frame.height)
        for result in results {
            #expect(result.row.label.maximumNumberOfLines == 0 && result.row.label.cell?.truncatesLastVisibleLine == false)
            #expect(result.row.label.stringValue == result.sentence && result.row.accessibilityLabel() == result.sentence)
            #expect(result.button.frame.minY == result.row.label.frame.maxY + 2)
            #expect(result.row.bounds.contains(result.button.frame) && result.button.keyEquivalent.isEmpty)
        }
    }

    /// N28L-3: a dismissible line whose action wraps under its sentence keeps its ✕ in the band's trailing corner, on the
    /// first row and clear of the words, and its action at the sentence's start, where the ✕ sat before the action in the
    /// middle of the notice; the ✕ shows at rest.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theCloseKeepsTheTrailingCornerWhenTheActionWraps(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 260
        let font = NSFont.systemFont(ofSize: 12.5)
        let oneLine = NSLayoutManager().defaultLineHeight(for: font)
        let palette = Self.colours(Placement(appearance: appearance, surface: .sidebar))
        let button = NSButton(title: "Turn On…", target: nil, action: nil)
        let close = NSButton(title: "", target: nil, action: nil)
        let row = StatusLineView(
            text: "Notifications are off for Fabric, so you will miss what people send you", glyph: .waiting, attributes: [.font: font],
            font: font, wrapsFullText: true, button: button, dismissButton: close, look: { _ in palette }, reducesMotion: { true })

        // Act
        let size = CGSize(width: width, height: row.rowHeight(forWidth: width))
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })

        // Assert
        #expect(close.frame.maxX == width - HealthLineMetrics.trailing, "the ✕ is at the trailing edge: \(close.frame)")
        #expect(close.frame.midY < row.label.frame.minY + oneLine, "the ✕ is on the first row: \(close.frame), words \(row.label.frame)")
        #expect(!close.frame.intersects(row.label.frame) && !close.frame.intersects(button.frame))
        #expect(button.frame.minX == row.label.frame.minX && button.frame.minY >= row.label.frame.maxY)
        #expect(row.showsDismiss)
    }

    /// A link line is one line at the narrowest sidebar: its words are the button, standing where a sentence starts, no
    /// sentence drawn beside it, and a press runs the remedy; the same words as a sentence with a remedy stack to two
    /// lines (A128). Fails if the link line wrapped, drew its words twice, or sat at the trailing edge.
    @Test func aLinkLineStaysOneLine() throws {
        // Arrange
        var pressed = 0
        let font = NSFont.systemFont(ofSize: 12.5)
        let palette = Self.colours(Placement(appearance: .light, surface: .sidebar))
        let words = "Syncing history 82%"
        let link = StatusLineView(
            text: words, placement: .link, glyph: .waiting, attributes: [.font: font], font: font,
            button: NSButton(title: words, target: nil, action: nil), look: { _ in palette }, reducesMotion: { true }, action: { pressed += 1 })
        let sentence = StatusLineView(
            text: words, glyph: .waiting, attributes: [.font: font], font: font,
            button: NSButton(title: "Open Settings…", target: nil, action: nil), look: { _ in palette }, reducesMotion: { true })
        let width: CGFloat = 175

        // Act
        link.frame = CGRect(x: 0, y: 0, width: width, height: link.rowHeight(forWidth: width))
        link.layoutSubtreeIfNeeded()
        link.button?.performClick(nil)

        // Assert
        #expect(link.rowHeight(forWidth: width) == StatusLineView.height)
        #expect(sentence.rowHeight(forWidth: width) > StatusLineView.height)
        #expect(link.label.isHidden)
        #expect(abs((link.button?.frame.minX ?? 0) - link.label.frame.minX) < 0.5)
        #expect(pressed == 1)
    }

    /// A mounted wait follows motion changes and releases its observation when the row detaches.
    @Test func waitingIndicatorStopsWhenMotionChanges() throws {
        // Arrange
        let size = CGSize(width: 260, height: 28)
        let palette = Self.colours(Placement(appearance: .light, surface: .sidebar))
        let font = NSFont.systemFont(ofSize: 12.5)
        var motionChange: ((Bool) -> Void)?
        var stopCount = 0
        let row = StatusLineView(
            text: "Waiting for the server…", glyph: .waiting, attributes: [.font: font], font: font,
            look: { _ in palette }, reducesMotion: { false },
            observeMotion: { changed in
                motionChange = changed
                return {
                    stopCount += 1
                    motionChange = nil
                }
            })
        let spinner = try #require(row.glyph as? WaitingSpinner)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        // Act
        window.contentView = row
        let ready = spinner.isSpinning
        motionChange?(true)
        let reduced = spinner.isSpinning
        motionChange?(false)
        let restored = spinner.isSpinning
        window.contentView = nil

        // Assert
        #expect(ready && !reduced && restored && spinner.isDisplayedWhenStopped)
        #expect(motionChange == nil && stopCount == 1)
    }

    /// Exercises the kit without starting an account or mounting a real frontmost window.
    private static func fixture(
        _ variant: Variant, _ placement: Placement, action: @escaping () -> Void = {}, dismiss: @escaping () -> Void = {}
    ) -> (row: StatusLineView, close: NSButton?) {
        let font = NSFont.systemFont(ofSize: 12.5)
        let button = variant.actionTitle.map { NSButton(title: $0, target: nil, action: nil) }
        let close = variant == .dismissible ? NSButton(title: "×", target: nil, action: nil) : nil
        let glyph = variant.symbolName.flatMap { name in
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        }.map { StatusLineView.Glyph.symbol($0, opaqueTint: variant == .dismissible && placement.surface == .sidebar) } ?? .waiting
        let palette = colours(placement)
        let row = StatusLineView(
            text: variant.sentence, accessibilityLabel: variant == .overflow ? "2 more" : nil,
            placement: variant == .overflow ? .overflow : .line, glyph: glyph,
            attributes: [.font: font, .foregroundColor: palette.progress], font: font,
            progress: variant == .progress ? 0.42 : nil,
            button: button, dismissButton: close, look: { _ in palette }, reducesMotion: { true }, action: action, dismiss: dismiss)
        return (row, close)
    }

    /// Distinct colours make the track, progress, and symbol separate in each placement.
    private static func colours(_ placement: Placement) -> StatusLineLook {
        let dark = placement.appearance == .dark || placement.appearance == .increasedDark
        let track: NSColor = placement.surface == .sidebar ? .gray : .blue
        let progress: NSColor = dark ? .white : .black
        let glyphTint: NSColor = placement.appearance.increasedContrast ? .systemYellow : .systemOrange
        return StatusLineLook(track: track, progress: progress, glyphTint: glyphTint)
    }
}
