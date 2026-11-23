import AppKit
import FabricComponents
import Testing

/// Exercises the browser's disclosure and Join All layouts in each appearance.
@MainActor
struct SpaceBrowserGalleryTests {
    /// The name list is bounded and the keyboard disclosure keeps its full-width target.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func browserFitsItsDisclosureAndQuestion(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/space-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 820, height: 640)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        var measuredList: CGFloat?
        var measuredGroup: CGFloat?
        for state in State.allCases {
            let sample = Sample(state: state, appearance: native)
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in sample.page })
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appending(path: "\(state)-\(appearance).png"))
            if let list = sample.names { measuredList = list.frame.height }
            measuredGroup = sample.group.frame.height
        }

        // Assert
        #expect(measuredList.map { abs($0 - (8 * 22 + 2 * 4 + 2)) < 0.5 } == true)
        #expect(measuredGroup == 28)
    }

    /// A click paints the held state and acts on release inside; crossing the edge cancels even after re-entry.
    @Test(arguments: [false, true])
    func disclosureWaitsForReleaseAndCancelsADragOutside(dragOut: Bool) throws {
        // Arrange
        let ink = NSColor(srgbRed: 0.24, green: 0.42, blue: 0.62, alpha: 1)
        let label = NSTextField(labelWithString: "⌄  Design")
        label.translatesAutoresizingMaskIntoConstraints = false
        let group = SpaceGroupDisclosure(
            title: "Design", row: label, collapsed: false,
            focusRing: NSView(), hoverInk: { _ in .clear }, pressedInk: { _ in ink })
        group.frame = CGRect(x: 0, y: 0, width: 220, height: 28)
        var toggles = 0
        group.onClick = { toggles += 1 }
        let inside = CGPoint(x: 20, y: 14)
        let outside = CGPoint(x: 240, y: 14)
        let down = try Self.pointer(.leftMouseDown, at: inside)
        let leave = try Self.pointer(.leftMouseDragged, at: outside)
        let reenter = try Self.pointer(.leftMouseDragged, at: inside)
        let up = try Self.pointer(.leftMouseUp, at: inside)

        // Act
        group.mouseDown(with: down)
        let onDown = toggles
        let held = group.layer?.backgroundColor
        if !dragOut {
            let bitmap = try #require(ComponentGallery.bitmap(size: group.frame.size, appearance: .light) { _ in group })
            try MessageGalleryPictures.save(bitmap, as: "space-group-pressed")
        }
        if dragOut {
            group.mouseDragged(with: leave)
            group.mouseDragged(with: reenter)
        }
        group.mouseUp(with: up)

        // Assert
        #expect(onDown == 0)
        #expect(held == ink.cgColor)
        #expect(group.layer?.backgroundColor == nil)
        #expect(toggles == (dragOut ? 0 : 1))
    }

    /// A local test event that never enters the system event stream.
    private static func pointer(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// The sight and input states the component owns.
    private enum State: CaseIterable {
        /// Expanded and receiving the page's hover.
        case expanded
        /// Collapsed with no rows visible.
        case collapsed
        /// A room whose join is still queued.
        case queued
        /// Waiting for the room list before asking a question.
        case finding
        /// Asking for confirmation with more than eight names.
        case asking
        /// Joining the confirmed rooms in the page's existing footer.
        case joining
    }

    /// Supplies existing AppKit control and label slots to the shipped layouts.
    @MainActor
    private struct Sample {
        /// The illustrated browser document.
        let page: FlippedFormDocumentView
        /// The disclosure, which the list's hover chooses.
        let group: SpaceGroupDisclosure
        /// The room names when the confirmation is displayed.
        let names: NSScrollView?

        /// Wires the selected layout with fictional titles.
        init(state: State, appearance: NSAppearance) {
            let page = FlippedFormDocumentView()
            self.page = page
            page.wantsLayer = true
            appearance.performAsCurrentDrawingAppearance {
                page.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            let title = Self.label("Conversations in Design")
            title.font = .boldSystemFont(ofSize: 18)
            let subtitle = Self.label("Example space on example.org")
            let heading = FlippedFormDocumentView()
            heading.translatesAutoresizingMaskIntoConstraints = false
            let close = Self.button("×")
            SpaceBrowserLayout.installHeader(in: heading, title: title, subtitle: subtitle, close: close, rule: Self.rule())
            let disclosure = Self.label(state == .collapsed ? "›  Design" : "⌄  Design")
            let focus = NSView()
            focus.isHidden = true
            let group = SpaceGroupDisclosure(title: "Design", row: disclosure, collapsed: state == .collapsed, focusRing: focus,
                                             hoverInk: { _ in .controlColor }, pressedInk: { _ in .secondaryLabelColor })
            self.group = group
            group.showHover(state == .expanded)
            let room = state == .queued ? Self.queuedRoom() : Self.label("Design critique")
            let rows: [NSView] = state == .collapsed ? [group] : [group, room, Self.label("Component reviews")]
            let column = AppKitFormLayout.column(rows, spacing: SpaceBrowserLayout.groupGap)
            group.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            if state == .queued {
                room.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
            let band = NSView()
            band.translatesAutoresizingMaskIntoConstraints = false
            let action: NSView
            if state == .joining {
                let spinner = ProgressArcView(animates: false) { _ in .controlAccentColor }
                action = AppKitFormLayout.submissionProgress(indicator: spinner, sentence: Self.label("Joining 2 more rooms…"))
            } else {
                action = Self.button("Join All")
            }
            _ = SpaceBrowserLayout.install(in: page, header: heading, column: column, band: band, rule: Self.rule(), action: action, windowSize: nil)

            let card = NSView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.wantsLayer = true
            appearance.performAsCurrentDrawingAppearance {
                card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            }
            card.layer?.cornerRadius = SpaceJoinAllLayout.radius
            let cancel = Self.button("Cancel")
            switch state {
            case .expanded, .collapsed, .queued, .joining:
                names = nil
            case .finding:
                names = nil
                let sentence = "Finding every room in Design…"
                let spinner = ProgressArcView(animates: false) { _ in .controlAccentColor }
                let progress = AppKitFormLayout.submissionProgress(indicator: spinner, sentence: Self.label(sentence))
                SpaceJoinAllLayout.install(in: card, content: [progress, Self.label("No rooms are joined yet.")],
                                           actions: [cancel], title: sentence)
                SpaceJoinAllLayout.present(card: card, on: Self.scrim(), in: page)
            case .asking:
                let names = SpaceJoinAllLayout.list((1...12).map { Self.label("Design room \($0)") }, label: "Rooms to join")
                self.names = names
                let question = "Join 12 rooms in Design?"
                SpaceJoinAllLayout.install(in: card, content: [Self.label(question), Self.label("People in these rooms will see you join."), names],
                                           actions: [cancel, Self.button("Join")], title: question)
                SpaceJoinAllLayout.present(card: card, on: Self.scrim(), in: page)
            }
        }

        /// Seats a queued join caption in the directory row's measured text column.
        private static func queuedRoom() -> NSView {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let portrait = PersonPictureView(size: .avatar(DirectoryRoomRowLayout.portraitSide))
            portrait.unknownFill = .quaternaryLabelColor
            let title = label("Design critique")
            title.font = .systemFont(ofSize: DirectoryRoomRowLayout.titleSize, weight: .semibold)
            let caption = label("Join queued")
            caption.font = .systemFont(ofSize: DirectoryRoomRowLayout.captionSize)
            caption.textColor = .secondaryLabelColor
            let text = AppKitFormLayout.column([title, label("42 members"), caption], spacing: DirectoryRoomRowLayout.lineGap)
            let actions = NSView()
            actions.translatesAutoresizingMaskIntoConstraints = false
            DirectoryRoomRowLayout.install(in: row, portrait: portrait, text: text, actions: actions, hasCaption: true)
            NSLayoutConstraint.activate([
                actions.widthAnchor.constraint(equalToConstant: 0),
                actions.heightAnchor.constraint(equalToConstant: 0),
            ])
            return row
        }

        /// Supplies a fit-sized label without autoresizing constraints.
        private static func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }

        /// Supplies the slot for a native action.
        private static func button(_ title: String) -> NSButton {
            let button = NSButton(title: title, target: nil, action: nil)
            button.translatesAutoresizingMaskIntoConstraints = false
            return button
        }

        /// The page dims while the Join All question is visible.
        private static func scrim() -> NSView {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.3).cgColor
            return view
        }

        /// Supplies the dividing line that spans the header or footer.
        private static func rule() -> NSBox {
            let rule = NSBox()
            rule.boxType = .separator
            rule.translatesAutoresizingMaskIntoConstraints = false
            return rule
        }
    }
}
