import AppKit
import FabricComponents
import Testing

/// The common C38 stack in every measured placement and relevant action state.
@MainActor
struct ContentStateGalleryTests {
    /// Both empty and failed reads use the existing card with just the actions their host can honor.
    enum Example: CaseIterable, Sendable {
        /// A known empty result.
        case empty
        /// A failed read offering a retry.
        case failedWithRetry
        /// A refusal with no available remedy.
        case failedWithoutRetry
        /// A Pins state at its higher anchor.
        case upperCard
        /// The Threads empty state.
        case emoji
        /// The short form of an empty filtered sidebar.
        case sidebarLine
        /// An empty sidebar with the supported creation actions.
        case sidebarWithActions
        /// Slack's empty sidebar find with its search button.
        case sidebarFind
        /// A locked account where no support is offered.
        case blockedWithoutRemedy
        /// A blocked store with two supported remedies.
        case blockedWithRemedies

        /// The geometry available to this surface.
        var placement: ContentStateView.Placement {
            switch self {
            case .empty, .failedWithRetry, .failedWithoutRetry: .card
            case .upperCard: .upperCard
            case .emoji: .emojiCard
            case .sidebarLine, .sidebarWithActions: .sidebar
            case .sidebarFind: .sidebarFind
            case .blockedWithoutRemedy, .blockedWithRemedies: .blockingPage
            }
        }

        /// A state describes an outcome in a short heading.
        var heading: String {
            switch self {
            case .empty: "No results"
            case .failedWithRetry, .failedWithoutRetry: "Couldn’t load files"
            case .upperCard: "No pinned messages"
            case .emoji: "No threads yet"
            case .sidebarLine: "No unread conversations"
            case .sidebarWithActions: "No conversations"
            case .sidebarFind: "No conversations to show…"
            case .blockedWithoutRemedy: "Your account is locked"
            case .blockedWithRemedies: "Can’t read this account"
            }
        }

        /// Describes the next useful action or what happened where an explanation is available.
        var explanation: String? {
            switch self {
            case .emoji, .sidebarLine, .sidebarFind: nil
            case .empty: "Check the spelling or try a different search."
            case .failedWithRetry: "You can try loading the files again."
            case .failedWithoutRetry: "Your server refused this request."
            case .upperCard: "Pinned messages appear here."
            case .sidebarWithActions: "Start a conversation or join a room."
            case .blockedWithoutRemedy: "Ask your server administrator to unlock it."
            case .blockedWithRemedies: "The database could not be opened."
            }
        }

        /// The decorative mark, when this measured placement includes one.
        var mark: String? {
            switch self {
            case .emoji: "💬"
            case .sidebarWithActions, .blockedWithoutRemedy, .blockedWithRemedies: "◇"
            default: nil
            }
        }

        /// The host offers only current remedies.
        var actions: [String] {
            switch self {
            case .failedWithRetry: ["Try Again"]
            case .sidebarWithActions: ["New Message", "Browse Public Rooms"]
            case .sidebarFind: ["Search Workspace"]
            case .blockedWithRemedies: ["Quit", "Try Again"]
            default: []
            }
        }
    }

    /// The stack keeps each placement's anchor and measure, and never reserves a control for an unavailable remedy.
    @Test func emptyPageGivesTheTextAndActionPriorityOverArtAndRestoresItWhenSpaceReturns() {
        let art = NSImageView(image: NSImage(size: CGSize(width: 156, height: 116)))
        let title = Self.label("Drafts", bold: true, lines: 1)
        let action = NSButton(title: "New Message", target: nil, action: nil)
        action.sizeToFit()
        let state = ContentStateView(placement: .emptyPage, spokenText: "Drafts", illustration: art, heading: title, actions: [action])
        for (width, height, compact) in [(440, 320, false), (440, 135, true), (170, 320, true), (440, 320, false)] {
            state.setFrameSize(CGSize(width: width, height: height))
            state.layoutSubtreeIfNeeded()
            #expect(art.isHidden == compact)
            #expect(!art.isAccessibilityElement())
            #expect(state.bounds.contains(title.frame) && state.bounds.contains(action.frame))
            #expect(action.frame.minY > title.frame.maxY)
            if !compact {
                #expect(state.bounds.contains(art.frame))
                #expect(art.frame.maxY + 8 == title.frame.minY)
            }
            let top = compact ? title.frame.minY : art.frame.minY
            #expect(abs(top + action.frame.maxY - state.bounds.height) <= 2)
        }
    }

    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func stateKeepsItsMeasuredAnchorAndOnlyOfferedControls(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = Self.label(example.heading, bold: true, lines: 1)
        let description = example.explanation.map { Self.label($0, lines: 2) }
        let art: NSView? = example.mark.map { mark in
            if example.placement == .emojiCard {
                return ContentStateView.makeEmoji(mark, font: .systemFont(ofSize: 28))
            }
            let size: CGFloat = example.placement == .sidebar ? 28 : 48
            let image = NSImage(systemSymbolName: "lock", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
            return ContentStateView.makeIllustration(image, color: .secondaryLabelColor)
        }
        let buttons = example.actions.map { name in
            let button = NSButton(title: name, target: nil, action: nil)
            button.sizeToFit()
            return button
        }
        let spoken = ([example.heading] + [example.explanation].compactMap { $0 }).joined(separator: ", ")
        let state = ContentStateView(
            placement: example.placement, spokenText: spoken, illustration: art, heading: title, details: [description].compactMap { $0 }, actions: buttons)
        let widths: [CGFloat] = example.placement == .sidebar || example.placement == .sidebarFind ? [220, 300] : [420, 840]

        // Act
        let passes = try widths.map { width in
            let size = CGSize(width: width, height: 420)
            _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in state })
            return (bounds: state.bounds, art: art?.frame, title: title.frame, detail: description?.frame, controls: buttons.map(\.frame))
        }

        // Assert
        #expect(state.accessibilityRole() == .group && state.accessibilityLabel() == spoken)
        #expect(state.subviews.compactMap { $0 as? NSButton }.map(\.title) == example.actions)
        #expect(art?.isAccessibilityElement() != true)
        #expect(!title.isSelectable && title.maximumNumberOfLines == 1)
        if let description {
            #expect(!description.isSelectable && description.maximumNumberOfLines == 2)
        }
        if let emoji = art as? NSTextField {
            #expect(emoji.font?.pointSize == 28 && emoji.alignment == .center)
        }
        if let illustration = art as? NSImageView {
            #expect(illustration.image != nil && illustration.contentTintColor == .secondaryLabelColor)
        }
        for pass in passes {
            let lastText = pass.detail ?? pass.title
            let first = pass.art ?? pass.title
            let bottom = pass.controls.map(\.maxY).max() ?? lastText.maxY
            #expect(pass.bounds.contains(first) && pass.bounds.contains(lastText))
            #expect(pass.controls.allSatisfy { pass.bounds.contains($0) && !$0.intersects(lastText) })
            switch example.placement {
            case .sidebar:
                #expect(first.minY == 24)
                #expect(pass.controls.first.map { $0.minY == lastText.maxY + 12 } ?? true)
                if let firstAction = pass.controls.first, let lastAction = pass.controls.last, pass.controls.count == 2 {
                    #expect(firstAction.maxY + 8 == lastAction.minY)
                }
            case .sidebarFind:
                #expect(first.minY == 34)
                #expect(pass.controls.first.map { $0.minY == lastText.maxY + 18 } ?? true)
            case .upperCard:
                #expect(abs((first.minY + bottom) / 2 - pass.bounds.height * 0.26) <= 2)
                #expect(pass.title.width == min(pass.bounds.width - 32, 360))
            case .emojiCard:
                #expect(first.maxY + 12 == pass.title.minY)
                #expect(abs(first.minY + bottom - pass.bounds.height) <= 2)
            case .emptyPage:
                break
            case .card, .blockingPage:
                #expect(abs(first.minY + bottom - pass.bounds.height) <= 2)
                let inset: CGFloat = example.placement == .card ? 16 : 24
                let cap: CGFloat = example.placement == .card ? 360 : 420
                #expect(pass.title.width <= min(pass.bounds.width - 2 * inset, cap))
                if let firstAction = pass.controls.first {
                    #expect(firstAction.minY == lastText.maxY + (example.placement == .card ? 16 : 20))
                }
            }
        }
    }

    /// The unreadable-store and obsolete-copy pages replace the generic status at the minimum window size.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func blockingStorePageReplacesCoveredCopy(newerCopy: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 688, height: 440)
        let bounds = CGRect(origin: .zero, size: size)
        let host = FlippedContainerView(frame: bounds)
        let body = FlippedContainerView(frame: bounds)
        let reason = newerCopy
            ? "This copy of Fabric is older than the data on this Mac. Open a newer copy."
            : "Fabric can't read this account's messages right now. Open Storage Settings to check the store."
        let heading = Self.label("Fabric Can't Read This Account", bold: true, lines: 1)
        let detail = Self.label(reason, lines: 2)
        let previous = Self.label(reason, bold: true, lines: 1)
        previous.frame = CGRect(x: 24, y: 200, width: 640, height: 40)
        host.addSubview(body)
        body.addSubview(previous)
        let symbol = try #require(NSImage(systemSymbolName: "externaldrive.badge.exclamationmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 48, weight: .regular)))
        let art = ContentStateView.makeIllustration(symbol, color: .secondaryLabelColor)
        let button = NSButton(title: newerCopy ? "Quit" : "Open Storage Settings…", target: nil, action: nil)
        button.sizeToFit()
        let state = ContentStateView(placement: .blockingPage, spokenText: reason, illustration: art, heading: heading, details: [detail], actions: [button])
        let slot = ContentStateView.BlockingSlot(view: host, body: body)

        // Act
        slot.show(state)
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { current in
            NSAppearance(named: current.appearance)?.performAsCurrentDrawingAppearance {
                host.wantsLayer = true
                host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            }
            return host
        })
        try FrameGalleryPicture.write(picture, named: "store-\(newerCopy ? "newer" : "unreadable")-\(appearance)")
        let drawing = (previous.isHiddenOrHasHiddenAncestor, state.frame, heading.frame, detail.frame, button.frame)
        slot.dismiss(state)

        // Assert
        #expect(drawing.0 && drawing.1 == bounds)
        #expect(drawing.2.maxY < drawing.3.minY && drawing.3.maxY < drawing.4.minY)
        #expect(state.accessibilityLabel() == reason && !host.subviews.contains { $0 === state })
        #expect(!previous.isHiddenOrHasHiddenAncestor && body.subviews.contains { $0 === previous })
    }

    /// A fixture's rendered copy remains distinct from the action label.
    private static func label(_ text: String, bold: Bool = false, lines: Int) -> NSTextField {
        let font: NSFont = bold ? .boldSystemFont(ofSize: 17) : .systemFont(ofSize: 13)
        let styled = ContentStateView.styledText(text, attributes: [.font: font, .foregroundColor: NSColor.labelColor], alignment: .center)
        return ContentStateView.makeLabel(styled, lines: lines)
    }
}
