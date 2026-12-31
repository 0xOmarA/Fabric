import AppKit
@testable import FabricComponents
import FabricTestScratchTesting
import FabricTestViews
import Testing

/// Activity's notification components retain their state without a session or a frontmost window.
@MainActor
struct ActivityFeedTests {
    @Test(arguments: [1, 2])
    func aLateMentionStaysReadableAndOpensTheSamePersonWhenResized(lines: Int) throws {
        let source = "@Alex has the files. " + String(repeating: "Collect a programme before the tour. ", count: 4)
            + "For keys ask @Noor Patel at the door."
        let pills = [
            ActivityFeedPill(range: (source as NSString).range(of: "@Alex"), isOwnMention: false, linkIndex: 0),
            ActivityFeedPill(range: (source as NSString).range(of: "@Noor Patel"), isOwnMention: true, linkIndex: 1)
        ]
        let preview = ActivityRowWords(source, pills: pills, style: .system, unread: true, lines: lines)
        for width in [400, 1800, 330, 480, 1800] {
            let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: 48)
            let links = preview.links(in: rect)
            let own = try #require(links.first { $0.0 == 1 })
            #expect(own.2 == "@Noor Patel")
            #expect(own.1.maxX <= rect.maxX && own.1.width > 50)
            if width == 1800 { #expect(links.map(\.0) == [0, 1]) }
            preview.applyColors(.system, unread: false)
            #expect(preview.links(in: rect).first(where: { $0.0 == 1 })?.1 == own.1)
        }
    }

    @Test(arguments: [
        "The nightly build finished and the updated report is available.",
        "First line\nSecond line",
        "עברית مع English and 日本語",
        "A\tvery-long-unbreakable-link-with-a-really-long-final-component"
    ])
    func previewHeightFollowsTextKitThroughoutAResize(_ text: String) {
        let cached = ActivityRowWords(text, pills: [], style: .system, unread: false, lines: 2)
        let reference = ActivityRowWords(text, pills: [], style: .system, unread: false, lines: 2)
        let widths = Array(stride(from: 630.0, through: 40, by: -2.5))
        for width in widths + widths.reversed() {
            #expect(cached.height(width: width) == reference.measuredHeight(at: width), "Width \(width)")
        }
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func cardContentSharesTheRowClickTargetWhileButtonsKeepTheirOwn(_ density: ActivityFeedDensity) {
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 100))
        let row = ActivityNotificationRowView()
        row.frame = host.bounds
        host.addSubview(row)
        row.show(.init(id: "mention", sender: "Kai", context: "Mention in Review", preview: "Ready?", time: "09:21",
                       unread: 1, reason: image("at")), density: density, style: .system,
                 cleared: false, selecting: false, focused: true) { _ in }
        row.layoutSubtreeIfNeeded()

        let visible = row.subviews.filter { !$0.isHidden && !$0.frame.isEmpty }
        let hits = visible.map { view in
            let point = CGPoint(x: view.frame.midX, y: view.frame.midY)
            return host.hitTest(row.convert(point, to: host))
        }

        for (view, hit) in zip(visible, hits) {
            if let button = view as? NSButton {
                #expect(hit === button || hit?.isDescendant(of: button) == true, "Click on \(button.accessibilityLabel() ?? "")")
            } else {
                #expect(hit === row, "Click on \(view)")
            }
        }
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func senderAndMentionActionsAreIndependentOfTheNotification(_ density: ActivityFeedDensity) throws {
        let row = ActivityNotificationRowView()
        row.frame = CGRect(x: 0, y: 0, width: 800, height: 100)
        let pill = ActivityFeedPill(range: NSRange(location: 0, length: 4), isOwnMention: true, linkIndex: 0)
        let entry = ActivityFeedRow(id: "row", sender: "Bob", context: "Mention in Review", preview: "@Ada hello", pills: [pill],
                                    time: "09:21", hasSenderLink: true)
        var activated: [ActivityFeedLink] = []
        var rowActions: [ActivityFeedAction] = []
        row.onLinkOpen = { _, link in activated.append(link) }
        row.show(entry, density: density, style: .system, cleared: false, selecting: false, focused: false) { rowActions.append($0) }
        row.layoutSubtreeIfNeeded()

        for label in ["Bob", "@Ada"] {
            let link = try #require(row.subviews.first { $0.accessibilityLabel() == label && $0.accessibilityRole() == .link })
            #expect(link.accessibilityPerformPress())
        }

        #expect(activated == [.sender, .pill(0)])
        #expect(rowActions.isEmpty)
        #expect(row.accessibilityPerformPress())
        #expect(rowActions == [.open("row")])
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func unreadCountsAndAppIdentitySurviveNarrowLayoutAndReuse(_ density: ActivityFeedDensity) throws {
        let view = ActivityNotificationRowView()
        var style = ActivityFeedStyle.system
        style.senderFont = .systemFont(ofSize: 15, weight: .black)
        var row = ActivityFeedRow(id: "build", sender: "Build", context: "Direct message", preview: "Ready",
                                  time: "10:25", avatar: image("person"), sourceBadge: "App")
        for count in [1, 12, 105, 0] {
            row.unread = count
            row.total = max(1, count)
            let height = ActivityNotificationRowView.height(for: row, density: density, style: style, width: 360)
            view.frame = CGRect(x: 0, y: 0, width: 360, height: height)
            view.show(row, density: density, style: style, cleared: false, selecting: false, focused: false) { _ in }
            view.layoutSubtreeIfNeeded()
            let labels = view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
            let name = try #require(labels.first { $0.stringValue == row.sender })
            let app = try #require(labels.first { $0.stringValue == "App" })
            let time = try #require(labels.first { $0.stringValue == row.time })
            #expect(name.frame.maxX <= app.frame.minX)
            #expect(app.frame.maxX <= time.frame.minX)
            #expect(name.textColor == (count == 0 ? style.rowText : style.unreadText))
            if count > 0 {
                #expect(view.accessibilityLabel()?.contains("\(count) unread") == true)
                if density == .detailed { #expect(name.font == style.senderFont) }
            }
            if count > 1 {
                let badge = try #require(labels.first { $0.stringValue == (count > 99 ? "99+" : String(count)) })
                if density == .dense {
                    #expect(app.frame.maxX < badge.frame.minX && badge.frame.maxX < time.frame.minX)
                } else {
                    #expect(time.frame.maxX < badge.frame.minX)
                }
                #expect(badge.frame.maxX <= view.bounds.width)
            } else {
                #expect(view.badgeSpace == 0)
            }
        }
    }

    @Test func reactionActionsFollowReadStateAndClearOnReuse() {
        let view = ActivityNotificationRowView()
        var row = ActivityFeedRow(id: "reaction", sender: "Jo", context: "Reaction", preview: "Reacted 🎉", time: "10:25",
                                  allowsMarkUnread: false)
        func show(cleared: Bool = false) -> [String] {
            view.show(row, density: .detailed, style: .system, cleared: cleared, selecting: false, focused: false) { _ in }
            return view.accessibilityCustomActions()?.map(\.name) ?? []
        }
        #expect(!show().contains("Mark as Unread"))
        #expect(!view.showsMark)
        row.unread = 1
        #expect(show().contains("Mark as Read"))
        row.unread = 0
        row.allowsMarkUnread = true
        #expect(show().contains("Mark as Unread"))
        #expect(!show(cleared: true).contains("Mark as Unread"))
    }

    @Test func checkingARowAndOpeningItsDetailAreSeparateActions() throws {
        let row = ActivityNotificationRowView()
        var actions: [ActivityFeedAction] = []
        row.show(.init(id: "dm", sender: "Kai", context: "Direct message", preview: "Ready?", time: "09:21", unread: 2, total: 3),
                 density: .detailed, style: .system, cleared: false, selecting: false, focused: false) { actions.append($0) }
        let checkbox = try #require(row.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "activity-select-dm" })
        #expect(!checkbox.isHidden && checkbox.cell?.accessibilityLabel() == "Select notification, Kai, Direct message, 09:21")

        checkbox.performClick(nil)
        let activated = row.accessibilityPerformPress()

        #expect(activated)
        #expect(actions == [.check("dm", range: false), .open("dm")])
        #expect(row.accessibilityLabel()?.contains("2 unread, 3 notifications") == true)
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func theSecondNotificationStaysUnderThePointerWhenCheckingTheFirst(_ density: ActivityFeedDensity) throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 598, height: 546)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let rows = ["Kai", "Nico"].map { name in
            ActivityFeedRow(id: name, sender: name, context: "Mention in Review",
                            preview: "Where are the visitors meeting before the show? Please let me know by ten.", time: "10:09")
        }
        var state = ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: rows, density: density)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }
        func check(_ index: Int) throws -> NSButton {
            let row = try #require(table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ActivityNotificationRowView)
            return try #require(row.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "activity-select-" + rows[index].id })
        }
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        let next = try check(1)
        let frame = next.convert(next.bounds, to: feed)
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try check(0).performClick(nil)
        #expect(table.selectedRow == 0)
        state.rows[0].checked = true
        state.checkedCount = 1
        state.filteredRowCount = 80
        state.selectAllOffered = true
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        let current = try check(1)
        #expect(!current.isHiddenOrHasHiddenAncestor)
        #expect(current.convert(current.bounds, to: feed) == frame)
        current.performClick(nil)
        #expect(table.selectedRow == 1)
        #expect(actions == [.check("Kai", range: false), .check("Nico", range: false)])
    }

    @Test func theQuestionAndFollowUpKeepTheirPlaceWhenTheDMIsRead() throws {
        var message = ActivityFeedRow(id: "dm", sender: "Tess Wu", context: "Direct message", preview: "The stage looks small.",
                                      time: "10:25", unread: 2, total: 2, threadSubject: "Are we moving the piano?")
        message.isDirectMessage = true
        let cell = ActivityNotificationRowView()
        func show() -> CGFloat {
            let height = ActivityNotificationRowView.height(for: message, density: .detailed, style: .system, width: 460)
            cell.frame = CGRect(x: 0, y: 0, width: 460, height: height)
            cell.show(message, density: .detailed, style: .system, cleared: false, selecting: false, focused: false) { _ in }
            cell.layoutSubtreeIfNeeded()
            return height
        }
        let initial = show()
        let question = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == message.threadSubject })
        let position = question.frame
        message.unread = 0
        message.status = "You wrote last"
        let answered = show()
        #expect(initial == answered && question.frame == position && !question.isHidden)
        #expect(cell.accessibilityLabel()?.contains("Direct message") == true)
        #expect(cell.accessibilityLabel()?.contains("You wrote last") == true)
    }

    @Test(arguments: [CGFloat(620), 1_200])
    func denseDMsShowTheReplyStatusWithoutRepeatingTheTabName(_ width: CGFloat) throws {
        var row = ActivityFeedRow(id: "iris", sender: "Iris", context: "Direct message", preview: "Is the cinema open?",
                                  time: "09:30", status: "You wrote last")
        row.isDirectMessage = true
        let cell = ActivityNotificationRowView()
        cell.frame.size = CGSize(width: width, height: 50)
        cell.show(row, density: .dense, style: .system, cleared: false, selecting: false, focused: false) { _ in }
        cell.layoutSubtreeIfNeeded()
        let text = cell.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        let status = try #require(text.first { $0.stringValue == row.status })
        #expect(status.frame.width >= status.attributedStringValue.size().width)
        #expect(!text.contains { $0.stringValue == row.context })
        #expect(cell.accessibilityLabel()?.contains("Direct message") == true)
        cell.showHover(.actions)
        #expect(!status.isHidden && status.frame.maxX < width - cell.denseActionInset - cell.actionWidth)
    }

    @Test func recycledRowsReplaceTheirTextStateAndActions() {
        let row = ActivityNotificationRowView()
        let old = ActivityFeedRow(id: "old", sender: "First account", context: "Mention", preview: "Old text", time: "09:03", unread: 1)
        let fresh = ActivityFeedRow(id: "fresh", sender: "New sender", context: "Thread", preview: "New text", time: "09:20", checked: true)
        var actions: [ActivityFeedAction] = []
        row.show(old, density: .dense, style: .system, cleared: false, selecting: false, focused: true) { actions.append($0) }

        row.show(fresh, density: .detailed, style: .system, cleared: true, selecting: true, focused: false) { actions.append($0) }
        let activated = row.accessibilityPerformPress()

        #expect(activated)
        #expect(actions == [.open("fresh")])
        #expect(row.accessibilityLabel()?.contains("Old text") == false)
        #expect(row.accessibilityLabel()?.contains("Checked") == true)
        #expect(row.accessibilityCustomActions()?.contains(where: { $0.name == "Restore" }) == true)
    }

    @Test func aMixedFacetKeepsDisclosureSeparateFromChecking() throws {
        let checklist = ActivityFacetChecklist(frame: CGRect(x: 0, y: 0, width: 280, height: 90))
        var checked: [String] = []
        var disclosed: [String] = []
        checklist.onCheck = { checked.append($0) }
        checklist.onDisclosure = { disclosed.append($0) }
        checklist.show([.init(id: "mentions", title: "Mentions", state: .mixed, expanded: false)])
        let stack = try #require(checklist.subviews.first as? NSStackView)
        let choice = try #require(stack.arrangedSubviews.first)
        let buttons = choice.subviews.compactMap { $0 as? NSButton }
        let parent = try #require(buttons.first { $0.title == "Mentions" })
        let expand = try #require(buttons.first { $0.accessibilityLabel() == "Expand Mentions" })
        let startedMixed = parent.state == .mixed

        expand.performClick(nil)
        let checkedAfterExpansion = checked
        parent.performClick(nil)

        #expect(startedMixed)
        #expect(checkedAfterExpansion.isEmpty)
        #expect(checked == ["mentions"])
        #expect(disclosed == ["mentions"])
    }

    @Test func aFlippedFilterCardHighlightsOnlyTheControlUnderThePointer() throws {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 84)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let checklist = ActivityFacetChecklist(frame: rect)
        window.contentView = checklist
        let long = String(repeating: "A really long label ", count: 5)

        checklist.show([.init(id: "mentions", title: "Mentions", expanded: false),
                        .init(id: "topics", title: long),
                        .init(id: "team", title: "Team", help: "From teammates")])
        checklist.layoutSubtreeIfNeeded()
        let stack = try #require(checklist.subviews.first as? NSStackView)
        let buttons = stack.arrangedSubviews.flatMap(\.subviews).compactMap { $0 as? ActivityFacetControl }.filter { !$0.isHidden }
        try #require(buttons.count == 4)

        #expect(buttons[0].toolTip == nil && buttons[2].toolTip == long && buttons[3].toolTip == "From teammates")
        for button in buttons {
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            for control in buttons { control.mouseMoved(with: event) }
            #expect(buttons.filter(\.hovered) == [button])
        }
    }

    @Test func filteringTheChecklistReusesTheSurvivingChoice() throws {
        let checklist = ActivityFacetChecklist(frame: CGRect(x: 0, y: 0, width: 280, height: 90))
        let blue = ActivityFacetOption(id: "blue", title: "Blue Horizon")
        let red = ActivityFacetOption(id: "red", title: "Red Lantern")
        checklist.show([blue, red])
        let stack = try #require(checklist.subviews.first as? NSStackView)
        let first = try #require(stack.arrangedSubviews.first)

        checklist.show([blue])
        let filtered = stack.arrangedSubviews
        checklist.show([red, blue])

        #expect(filtered == [first])
        #expect(stack.arrangedSubviews.last === first)
    }

    @Test func aScopeSearchChecksTheKeyboardChoiceOrAnUnambiguousResult() {
        let checklist = ActivityFacetChecklist(frame: CGRect(x: 0, y: 0, width: 280, height: 90))
        let first = ActivityFacetOption(id: "print", title: "Print")
        let last = ActivityFacetOption(id: "product", title: "Product")
        var checks: [String] = []
        checklist.onCheck = { checks.append($0) }

        checklist.show([first, .init(id: "private", title: "Private", isEnabled: false), last])
        checklist.checkChoice()

        #expect(checks.isEmpty)
        checklist.stepChoice(by: 1)
        checklist.stepChoice(by: 1)
        checklist.checkChoice()
        checklist.stepChoice(by: -1)
        checklist.checkChoice()
        #expect(checks == ["product", "print"])
        checklist.resetChoice()
        checklist.checkChoice()
        checklist.show([last])
        checklist.checkChoice()
        checklist.show([])
        checklist.checkChoice()
        #expect(checks == ["product", "print", "product"])
    }

    @Test func expandedFiltersFollowTheirParentInTheReadingOrder() throws {
        let checklist = ActivityFacetChecklist(frame: CGRect(x: 0, y: 0, width: 280, height: 90))
        let threads = ActivityFacetOption(id: "threads", title: "Threads")
        var mentions = ActivityFacetOption(id: "mentions", title: "Mentions", expanded: false)
        checklist.show([mentions, threads])

        mentions.expanded = true
        checklist.show([mentions, .init(id: "you", title: "You", indentation: 1), threads])
        let controls = try #require(checklist.accessibilityChildren() as? [NSButtonCell])
        let labels = controls.map { $0.accessibilityLabel() }

        #expect(labels == ["Mentions", "Collapse Mentions", "You", "Threads"])
    }

    /// An AppKit tracking area can extend past the button. Only the topmost button under the pointer lights up.
    @Test func toolbarHoverFollowsTheClickTarget() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 80), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = try #require(window.contentView)
        let first = ActivityToolbarButton(frame: CGRect(x: 16, y: 20, width: 60, height: 32))
        let second = ActivityToolbarButton(frame: first.frame.offsetBy(dx: 70, dy: 0))
        host.addSubview(first)
        host.addSubview(second)
        let point = CGPoint(x: first.frame.midX, y: first.frame.midY)
        let move = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0))

        first.mouseMoved(with: move)
        second.mouseMoved(with: move)
        let initial = (first.hovered, second.hovered)
        host.addSubview(NSView(frame: first.frame))
        first.mouseMoved(with: move)

        #expect(initial.0 && !initial.1)
        #expect(!first.hovered)
    }

    @Test func theActivityControlsExposeTheCurrentChoices() throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 980, height: 630)
        let picker = try #require(feed.subviews.flatMap(\.subviews).compactMap { $0 as? ActivityDensityToggle }.first)
        let unread = try #require(feed.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "activity-unreads" })
        #expect(picker.accessibilityRole() == .radioGroup)
        #expect(unread.cell?.accessibilityRole() == .checkBox)
        for selected in [false, true, false] {
            feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [],
                                        density: selected ? .dense : .detailed, unreadOnly: selected))
            #expect((unread.cell?.accessibilityValue() as? NSNumber)?.boolValue == selected)
            for button in [picker.detailed, picker.dense] {
                #expect(button.cell?.accessibilityRole() == .radioButton)
                #expect((button.cell?.accessibilityValue() as? NSNumber)?.boolValue == button.isOn)
            }
            #expect(picker.dense.isOn == selected && picker.detailed.isOn != selected)
        }
    }

    @Test func arrowsRevealAnOversizedSavedViewAndMoveBackOutOfIt() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 520), styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let feed = ActivityFeedPane()
        window.contentView = feed
        let full = "Invitations for international production and distribution"
        let tabs = [ActivityFeedTab(id: "all", title: "All"), ActivityFeedTab(id: "mine", title: full, unread: 3)]
        feed.show(ActivityFeedState(tabs: tabs, selectedTab: "all", rows: []))
        feed.layoutSubtreeIfNeeded()
        let strip = try #require(feed.subviews.flatMap(\.subviews).compactMap { $0 as? TabStripView }.first)
        let first = try #require(strip.buttons.first)
        let last = try #require(strip.buttons.last)
        try #require(last.isHidden)
        var focused: NSView?
        strip.moveFocus = { focused = $0 }
        func arrow(_ code: UInt16, from tab: NSButton) throws {
            tab.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        try arrow(124, from: first)
        #expect(focused === last && !last.isHidden)
        feed.show(ActivityFeedState(tabs: tabs, selectedTab: "mine", rows: []))
        feed.layoutSubtreeIfNeeded()
        #expect(!last.isHidden && strip.bounds.contains(last.frame))
        #expect(!first.isHidden && first.frame.maxX <= last.frame.minX)
        #expect(last.accessibilityLabel() == "\(full), 3 unread")
        try arrow(123, from: last)
        #expect(focused === first && !first.isHidden)
    }

    @Test func anUnreadTabShowsItsSpokenCountAndKeepsItsButtonWhenTheCountChanges() throws {
        let feed = ActivityFeedPane()
        feed.show(ActivityFeedState(tabs: [.init(id: "threads", title: "Threads", unread: 2)], selectedTab: "threads", rows: []))
        let strip = try #require(feed.subviews.flatMap(\.subviews).compactMap { $0 as? TabStripView }.first)
        let button = try #require(strip.buttons.first)
        let counted = button.accessibilityLabel()
        let width = button.intrinsicContentSize.width
        let mark = try #require(button.subviews.compactMap { $0 as? CountBadgeView }.first)
        #expect(!mark.isHidden && mark.digitsLabel.stringValue == "2")
        feed.show(ActivityFeedState(tabs: [.init(id: "threads", title: "Threads", unread: 106)], selectedTab: "threads", rows: []))
        #expect(button.intrinsicContentSize.width == width)
        #expect(mark.digitsLabel.stringValue == "99+" && button.accessibilityLabel() == "Threads, 106 unread")

        feed.show(ActivityFeedState(tabs: [.init(id: "threads", title: "Threads", showsUnreadDot: true)], selectedTab: "threads", rows: []))

        #expect(counted == "Threads, 2 unread")
        #expect(strip.buttons.first === button)
        #expect(button.accessibilityLabel() == "Threads, unread messages")
        #expect(!mark.isHidden && mark.digitsLabel.isHidden)
        feed.show(ActivityFeedState(tabs: [.init(id: "threads", title: "Threads")], selectedTab: "threads", rows: []))
        #expect(button.intrinsicContentSize.width == width)
        #expect(!button.subviews.contains { $0 is CountBadgeView && !$0.isHidden })
    }

    @Test func switchingViewsReusesTheVisibleRowWithoutCarryingOverTheSource() throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 840, height: 520)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let tabs = [ActivityFeedTab(id: "all", title: "All"), ActivityFeedTab(id: "direct", title: "Direct messages")]
        let before = ActivityFeedRow(id: "note", sender: "Kai", context: "Mention", preview: "Earlier note", time: "09:20", checked: true)
        let after = ActivityFeedRow(id: "meeting", sender: "Sarah", context: "Direct message", preview: "Where do we meet?", time: "09:23")
        feed.show(ActivityFeedState(tabs: tabs, selectedTab: "all", rows: [before], checkedCount: 1))
        feed.layoutSubtreeIfNeeded()
        let start = try checkedRow(0, of: table.numberOfRows, "the previous tab")
        let previous = try #require(table.view(atColumn: 0, row: start, makeIfNecessary: true) as? ActivityNotificationRowView)
        table.selectRowIndexes(IndexSet(integer: start), byExtendingSelection: false)

        feed.show(ActivityFeedState(tabs: tabs, selectedTab: "direct", rows: [], isLoading: true))
        feed.layoutSubtreeIfNeeded()
        let empty = table.numberOfRows == 0 && table.selectedRow == -1
        feed.show(ActivityFeedState(tabs: tabs, selectedTab: "direct", rows: [after]))
        feed.layoutSubtreeIfNeeded()
        let next = try checkedRow(0, of: table.numberOfRows, "the new tab")
        let current = try #require(table.view(atColumn: 0, row: next, makeIfNecessary: true) as? ActivityNotificationRowView)
        var opened: String?
        feed.onAction = { if case .open(let id) = $0 { opened = id } }
        let accepted = current.accessibilityPerformPress()

        #expect(empty)
        #expect(current === previous)
        #expect(current.accessibilityLabel() == after.spokenLabel)
        #expect(accepted && opened == after.id)
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func aNewVisitStartsAtTheTopUnlessThereIsASelectionInProgress(_ density: ActivityFeedDensity) throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 840, height: 490)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let rows = (0..<25).map { ActivityFeedRow(id: String($0), sender: "Kai", context: "Mention", preview: "Notes", time: "09:20") }
        var state = ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: rows, density: density)
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        feed.focusRow("19")
        state.rows.insert(.init(id: "dm", sender: "Sarah", context: "Direct message", preview: "Ready?", time: "09:21", unread: 1), at: 0)
        feed.show(state)
        let place = table.visibleRect.minY
        #expect(place > 0 && table.selectedRow == 20)
        state.checkedCount = 1
        feed.show(state)
        feed.focusOnEntry()
        #expect(table.visibleRect.minY == place && table.selectedRow == 20)
        state.checkedCount = 0
        feed.show(state)
        feed.focusOnEntry()
        #expect(table.visibleRect.minY == 0 && table.selectedRow == -1)
    }

    @Test func aLiveArrivalKeepsTheExistingRowsTrackingArea() throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 840, height: 520)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let earlier = ActivityFeedRow(id: "earlier", sender: "Kai", context: "Mention", preview: "Earlier note", time: "09:20")
        let newer = ActivityFeedRow(id: "newer", sender: "Sarah", context: "Direct message", preview: "New note", time: "09:23")
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [earlier]))
        feed.layoutSubtreeIfNeeded()
        let existingIndex = try checkedRow(0, of: table.numberOfRows, "activity before the new arrival")
        let existing = try #require(table.view(atColumn: 0, row: existingIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let tracking = try #require(existing.trackingAreas.first)

        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All", unread: 1)], selectedTab: "all", rows: [newer, earlier]))
        feed.layoutSubtreeIfNeeded()
        let keptIndex = try checkedRow(1, of: table.numberOfRows, "activity after the new arrival")
        let kept = table.view(atColumn: 0, row: keptIndex, makeIfNecessary: true) as? ActivityNotificationRowView

        #expect(kept === existing)
        #expect(kept?.trackingAreas.first === tracking)
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func movingOntoAnActionKeepsItsNotificationUntilThePointerLeavesTheBar(_ density: ActivityFeedDensity) throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 800, height: 480)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let above = ActivityFeedRow(id: "above", sender: "Kai", context: "Mention", preview: "An older note", time: "09:20")
        let target = ActivityFeedRow(id: "target", sender: "Sarah", context: "Mention", preview: "Ready?", time: "09:19", unread: 1)
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [above, target], density: density))
        feed.layoutSubtreeIfNeeded()
        let firstIndex = try checkedRow(0, of: table.numberOfRows, "activity notifications")
        let first = try #require(table.view(atColumn: 0, row: firstIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let secondIndex = try checkedRow(1, of: table.numberOfRows, "activity notifications")
        let second = try #require(table.view(atColumn: 0, row: secondIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let bar = try #require(feed.subviews.compactMap { $0 as? RowActionsBar }.first)
        let mark = try #require(bar.buttons.first as? NSButton)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }

        second.onHover(second.convert(CGPoint(x: 220, y: second.bounds.midY), to: nil))
        try #require(!bar.isHidden)
        let point = mark.convert(CGPoint(x: mark.bounds.midX, y: 8), to: nil)
        let box = second.convert(bar.box, from: bar)
        #expect(second.contentFrame.contains(box))
        #expect(table.row(at: table.convert(point, from: nil)) == 1)
        first.onHover(point)
        second.onHover(point)
        #expect(!bar.isHidden)
        mark.performClick(nil)
        first.onHover(first.convert(CGPoint(x: 220, y: first.bounds.midY), to: nil))
        mark.performClick(nil)
        #expect(actions == [.mark("target", unread: false), .mark("above", unread: true)])
        first.onHover(feed.convert(CGPoint(x: -2, y: 20), to: nil))
        #expect(bar.isHidden)
    }

    /// A relayout can send an enter to the stationary pointer after the keyboard moves focus.
    @Test(arguments: [ActivityFeedDensity.detailed, .dense])
    func keyboardActionsFollowFocusAcrossArrivalsAndRemovals(_ density: ActivityFeedDensity) throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 840, height: 640), styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let feed = ActivityFeedPane()
        window.contentView = feed
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let bar = try #require(feed.rowActions as? RowActionsBar)
        let mark = try #require(bar.buttons.first as? NSButton)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }
        func show(_ ids: [String]) {
            let rows = ids.map { ActivityFeedRow(id: $0, sender: $0, context: "Mention", preview: "Hello", time: "09:21", unread: $0 == "B" ? 1 : 0) }
            feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: rows, density: density))
            feed.layoutSubtreeIfNeeded()
        }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
            table.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: code)))
        }

        show(["A", "B", "C", "D"])
        feed.focusRow("A")
        let index = try checkedRow(0, of: table.numberOfRows, "activity before the new arrival")
        let first = try #require(table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ActivityNotificationRowView)
        let point = first.convert(CGPoint(x: 180, y: first.bounds.midY), to: nil)
        let move = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))

        feed.mouseMoved(with: move)
        try key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!), [.function, .numericPad])

        #expect(table.selectedRow == 1 && !bar.isHidden)
        first.onHover(point)
        mark.performClick(nil)
        feed.mouseMoved(with: move)
        feed.pauseReadingHover()
        #expect(bar.isHidden)
        feed.mouseMoved(with: move)
        #expect(!bar.isHidden)
        mark.performClick(nil)
        try key(49, " ", .shift)
        try key(8, "c")
        #expect(actions == [.mark("B", unread: false), .mark("A", unread: true), .check("B", range: true), .clear("B")])

        show(["new", "A", "C", "D"])
        #expect(table.selectedRow == 2 && !bar.isHidden)
        try key(8, "c", repeating: true)
        #expect(actions.last == .clear("B"))
        mark.performClick(nil)
        #expect(actions.last == .mark("C", unread: true))
        show(["new", "A"])
        #expect(table.selectedRow == 1)
        show(["other"])
        #expect(table.selectedRow == -1 && bar.isHidden)
    }

    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func denseInvitationKeepsTheAddressUntilTheRowIsReused(_ scale: CGFloat) throws {
        let row = ActivityNotificationRowView()
        let invite = ActivityFeedRow(id: "invite", sender: "Maya Chen", senderID: "@maya:localhost", context: "",
                                     preview: "Invitation to Print partners", time: "09:21", unread: 1)
        var style = ActivityFeedStyle.system
        style.scale = scale
        let height = ActivityNotificationRowView.height(for: invite, density: .dense, style: style, width: 406)
        row.frame = CGRect(x: 0, y: 0, width: 406, height: height)
        row.show(invite, density: .dense, style: style, cleared: false, selecting: false, focused: false) { _ in }
        row.layoutSubtreeIfNeeded()
        let fields = row.subviews.compactMap { $0 as? NSTextField }
        let address = try #require(fields.first { $0.stringValue == "@maya:localhost" })
        let frame = address.frame
        row.showHover(.actions)
        #expect(!address.isHidden && address.frame == frame && row.bounds.contains(frame))
        #expect(row.accessibilityLabel()?.contains("Maya Chen, @maya:localhost") == true)
        let regular = ActivityFeedRow(id: "message", sender: "Jun", context: "Design", preview: "Ready", time: "10:00")
        row.show(regular, density: .dense, style: style, cleared: false, selecting: false, focused: false) { _ in }
        row.layoutSubtreeIfNeeded()
        #expect(address.isHidden && address.stringValue.isEmpty)
        #expect(row.accessibilityLabel()?.contains("@maya") == false)
    }

    @Test(arguments: [400, 680, 940, 1200])
    func denseActionsReplaceMetadataWithoutMovingTheChannel(_ width: Int) throws {
        let row = ActivityNotificationRowView()
        let entry = ActivityFeedRow(id: "mention", sender: "Kai", context: "Mention in design", preview: "An update on tomorrow's review",
                                    time: "09:21", unread: 2, reason: image("at"), status: "Replied to an earlier message")
        row.frame = CGRect(x: 0, y: 0, width: width, height: 50)
        row.show(entry, density: .dense, style: .system, cleared: false, selecting: false, focused: false) { _ in }
        row.layoutSubtreeIfNeeded()
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        let context = try #require(labels.first { $0.stringValue == entry.context })
        let timestamp = try #require(labels.first { $0.stringValue == entry.time })
        let status = try #require(labels.first { $0.stringValue == entry.status })
        let count = try #require(labels.first { $0.stringValue == "2" })
        let frame = context.frame
        #expect(context.isHidden == (width == 400))
        #expect(!timestamp.isHidden && !count.isHidden)
        if width == 1200 {
            #expect(!status.isHidden && status.frame.minX > frame.maxX)
            #expect(status.frame.width >= status.attributedStringValue.size().width)
        }

        for hover in [ActivityNotificationRowView.Hover.passing, .checkbox] {
            row.showHover(hover)
            #expect(!timestamp.isHidden && !count.isHidden)
        }
        row.showHover(.actions)
        row.layoutSubtreeIfNeeded()

        #expect(context.frame == frame && context.isHidden == (width == 400))
        #expect(timestamp.isHidden && !count.isHidden)
        let actions = row.bounds.width - row.denseActionInset - row.actionWidth
        #expect(count.frame.maxX < actions || count.frame.minX >= actions + row.actionWidth)
        if !context.isHidden {
            #expect(frame.maxX < row.bounds.width - row.denseActionInset - row.actionWidth)
        }
        row.showHover(.none)
        #expect(!timestamp.isHidden && !count.isHidden)
    }

    @Test func denseSenderKeepsTheDistinctPartOfALongAddressAboveThePreview() throws {
        let address = "@project.review.2027.contract.lead:localhost"
        var entry = ActivityFeedRow(id: "message", sender: "Priya Chakravorty", senderID: address,
                                    context: "Direct message", preview: "What time is the meeting?", time: "09:21")
        entry.shortSenderID = "@…contract.lead"
        let row = ActivityNotificationRowView()
        row.frame = CGRect(x: 0, y: 0, width: 604, height: 50)
        row.show(entry, density: .dense, style: .system, cleared: false, selecting: false, focused: false) { _ in }
        row.layoutSubtreeIfNeeded()
        let fields = row.subviews.compactMap { $0 as? NSTextField }
        let handle = try #require(fields.first { $0.stringValue == address || $0.stringValue == entry.shortSenderID })
        let context = try #require(fields.first { $0.stringValue == entry.context })
        #expect(!context.isHidden && !handle.frame.intersects(context.frame))
        #expect(handle.toolTip == address && row.accessibilityLabel()?.contains(address) == true)
        row.frame.size.width = 400
        row.layoutSubtreeIfNeeded()
        #expect(handle.stringValue == entry.shortSenderID)
        let name = try #require(fields.first { $0.stringValue == entry.sender })
        #expect(!name.isHidden && !handle.isHidden && !name.frame.intersects(handle.frame))
    }

    @Test func changingActivityTabKeepsTheKeyboardUntilTheNewListIsKnownToBeEmpty() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 810, height: 560), styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let feed = ActivityFeedPane()
        window.contentView = feed
        let item = ActivityFeedRow(id: "thread", sender: "Jun", context: "Launch", preview: "Ready?", time: "14:00")
        let tabs = [ActivityFeedTab(id: "all", title: "All"), ActivityFeedTab(id: "threads", title: "Threads")]
        func show(_ tab: String, _ rows: [ActivityFeedRow], loading: Bool = false) {
            feed.show(ActivityFeedState(tabs: tabs, selectedTab: tab, rows: rows, isLoading: loading))
            feed.layoutSubtreeIfNeeded()
        }
        show("all", [item])
        try #require(window.makeFirstResponder(feed.keyboardTarget))
        show("threads", [], loading: true)
        show("threads", [item])
        #expect(window.firstResponder === feed.keyboardTarget)
        show("threads", [])
        #expect(window.firstResponder !== feed.keyboardTarget)
    }

    @Test(arguments: [340, 530, 1000])
    func filteringKeepsTheFirstRowInPlaceAndLetsDownEnterTheList(width: Int) throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 520), styleMask: .borderless, backing: .buffered, defer: true)
        let feed = ActivityFeedPane()
        window.contentView = feed
        let item = ActivityFeedRow(id: "new", sender: "Sara", context: "Mention", preview: "Ready?", time: "09:30")
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [item]))
        feed.layoutSubtreeIfNeeded()
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let list = try #require(table.enclosingScrollView)
        let top = list.frame.minY
        feed.focusSearch()
        let field = try #require(feed.subviews.compactMap { $0 as? NSSearchField }.first)
        // A nonempty NSSearchField exposes the native cancel cell to accessibility even under our close button.
        let nativeCancel = try #require((field.cell as? NSSearchFieldCell)?.cancelButtonCell)
        #expect(nativeCancel.isTransparent && !nativeCancel.isAccessibilityElement())
        #expect(!field.isHidden && field.frame.width <= 500 && field.frame.width >= 180)
        #expect(field.frame.maxY < top)
        #expect(list.frame.minY == top)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(window.firstResponder === table)
        #expect(table.selectedRow == 0)
        feed.focusSearch()
        try #require(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        feed.layoutSubtreeIfNeeded()
        #expect(field.isHidden && list.frame.minY == top)
        window.orderOut(nil)
    }

    @Test func aFilteredInboxNamesTheConstraintAndLetsTheReaderResetIt() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 480), styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let feed = ActivityFeedPane()
        window.contentView = feed
        var state = ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [],
                                      activeFilterCount: 1, filterNames: ["Invitations"], canReset: true)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        let filter = try #require(feed.filterAnchor as? ActivityToolbarButton)
        let reset = try #require(feed.subviews.compactMap { $0 as? ActivityToolbarButton }.first { $0.words == "Reset" })
        #expect(filter.words == "Invitations")
        #expect(!reset.isHidden && !reset.frame.intersects(filter.frame))
        reset.performClick(nil)
        #expect(actions == [.reset])
        state.activeFilterCount = 0
        state.filterNames = []
        state.canReset = false
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        #expect(reset.isHidden && filter.words == nil)
    }

    @Test func downBrowsesResultsWhileReturnStartsAReplyToTheFirstCurrentMatch() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 480), styleMask: .borderless, backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let feed = ActivityFeedPane()
        window.contentView = feed
        let item = ActivityFeedRow(id: "new", sender: "Sara", context: "Mention", preview: "Ready?", time: "09:30")
        let filter = "ready"
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [item], query: filter))
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let field = try #require(feed.subviews.compactMap { $0 as? NSSearchField }.first)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }
        feed.focusSearch()
        let cell = try #require(field.cell)
        #expect(cell.accessibilityLabel() == "Search activity")
        #expect(cell.accessibilityChildren()?.isEmpty == true)

        for code: UInt16 in [126, 53] {
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            #expect(window.firstResponder === table && table.selectedRow == 0)
            let key = code == 126 ? String(UnicodeScalar(NSUpArrowFunctionKey)!) : "\u{1b}"
            table.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
            let editing = try #require(field.currentEditor() as? NSTextView)
            #expect(editing.string == filter && editing.selectedRange() == NSRange(location: 0, length: filter.count))
        }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.string = "pending"
        editor.didChangeText()
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))

        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(window.firstResponder === editor)
        #expect(actions == [.search("pending")])
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [item], query: "pending"))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(actions == [.search("pending"), .reply(item.id)])
        #expect(!feed.canTypeInDetail)
    }

    @Test(arguments: [CGFloat(420), 650, 1_300])
    func denseControlsStayUnderTheSamePointerAcrossGroups(width: CGFloat) {
        let row = ActivityNotificationRowView()
        row.frame.size = CGSize(width: width, height: 50)
        var positions = Set<CGFloat>()
        for count in [1, 2, 105, 0] {
            let entry = ActivityFeedRow(id: "lamp", sender: "Nora", context: "Gallery", preview: "All set?", time: "11:25", unread: count)
            row.show(entry, density: .dense, style: .system, cleared: false, selecting: false, focused: false) { _ in }
            row.layoutSubtreeIfNeeded()
            row.showHover(.actions)
            positions.insert(row.denseActionInset)
        }
        #expect(positions.count == 1)
    }

    @Test func detailedRowsLeaveSpaceForActionsWithoutReflowingOnHover() throws {
        let style = ActivityFeedStyle.system
        let item = ActivityFeedRow(id: "new", sender: "Ava", context: "Mention", preview: "Can you review the new layout this afternoon?", time: "09:30", unread: 2)
        let height = ActivityNotificationRowView.height(for: item, density: .detailed, style: style, width: 460, reservesActions: true)
        let regular = ActivityNotificationRowView.height(for: item, density: .detailed, style: style, width: 460)
        #expect(height > regular)
        let row = ActivityNotificationRowView(style: style)
        row.frame.size = CGSize(width: 460, height: height)
        row.show(item, density: .detailed, style: style, cleared: false, selecting: false, focused: false, reservesActions: true) { _ in }
        row.layoutSubtreeIfNeeded()
        let fields = row.subviews.compactMap { $0 as? NSTextField }
        let badge = try #require(fields.first { $0.stringValue == "2" })
        let source = try #require(fields.first { $0.stringValue == "Mention" })
        let original = [source.frame, badge.frame]
        row.showHover(.actions)
        row.layoutSubtreeIfNeeded()
        #expect(!badge.isHidden)
        #expect([source.frame, badge.frame] == original)
        row.showHover(.none)
        #expect(badge.frame.maxX < row.bounds.maxX - row.actionWidth)
    }

    @Test func aMovingOrRetiredToolbarEndsItsButtonHoverAndTooltip() throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 800, height: 480)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let original = ActivityFeedRow(id: "target", sender: "Kai", context: "Mention", preview: "Ready?", time: "11:00", unread: 1)
        var state = ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [original])
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        let cellIndex = try checkedRow(0, of: table.numberOfRows, "activity notifications")
        let cell = try #require(table.view(atColumn: 0, row: cellIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let bar = try #require(feed.subviews.compactMap { $0 as? RowActionsBar }.first)
        let mark = try #require(bar.buttons.first as? IconButtonView)
        var dismissed = false
        feed.onDismissActions = { dismissed = $0 === bar }

        cell.onHover(cell.convert(CGPoint(x: 200, y: cell.bounds.midY), to: nil))
        feed.layoutSubtreeIfNeeded()
        let content = feed.convert(cell.contentFrame, from: cell)
        let controls = feed.convert(bar.box, from: bar)
        #expect(content.contains(controls))
        let hit = mark.frame
        mark.setHovered(true, animated: false)
        #expect(mark.frame == hit)
        #expect(mark.cell?.accessibilityLabel() == mark.accessibilityLabel())
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        #expect(feed.pointingAtActions)
        #expect(!dismissed)

        state.rows.insert(.init(id: "new", sender: "Sarah", context: "Direct message", preview: "Hi", time: "11:03"), at: 0)
        feed.show(state)
        feed.layoutSubtreeIfNeeded()
        #expect(!feed.pointingAtActions)
        #expect(dismissed)
        dismissed = false
        feed.clearActionHover()
        #expect(dismissed)
        #expect(bar.isHidden)
    }

    @Test func crossingRowsAndScrollingShowActionsOnlyAtTheIntendedTarget() async throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 800, height: 480)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let rows = (0..<14).map {
            ActivityFeedRow(id: String($0), sender: "Kai", context: "Mention", preview: "Note", time: "11:00", unread: 1)
        }
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: rows))
        feed.layoutSubtreeIfNeeded()
        let bar = try #require(feed.subviews.compactMap { $0 as? RowActionsBar }.first)
        let mark = try #require(bar.buttons.first as? IconButtonView)
        let firstIndex = try checkedRow(0, of: table.numberOfRows, "activity notifications")
        let first = try #require(table.view(atColumn: 0, row: firstIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let secondIndex = try checkedRow(1, of: table.numberOfRows, "activity notifications")
        let second = try #require(table.view(atColumn: 0, row: secondIndex, makeIfNecessary: true) as? ActivityNotificationRowView)
        let start = first.convert(CGPoint(x: 718, y: first.bounds.midY), to: nil)
        let end = second.convert(CGPoint(x: 208, y: second.bounds.midY), to: nil)
        var actions: [ActivityFeedAction] = []
        feed.onAction = { actions.append($0) }
        let rest = AsyncStream<Void>.makeStream()
        var events = rest.stream.makeAsyncIterator()
        feed.pointerAfterRest = {
            if Task.isCancelled { return nil }
            rest.continuation.yield()
            rest.continuation.finish()
            return end
        }

        first.onHover(first.convert(CGPoint(x: 208, y: first.bounds.midY), to: nil))
        #expect(bar.isHidden)
        second.onHover(end)
        #expect(bar.isHidden)
        first.onHover(first.convert(CGPoint(x: 31, y: first.bounds.midY), to: nil))
        #expect(bar.isHidden)
        first.onHover(first.convert(CGPoint(x: 208, y: first.bounds.midY), to: nil))
        #expect(!bar.isHidden)
        second.onHover(end)
        #expect(bar.isHidden)
        first.onHover(start)
        #expect(!bar.isHidden)
        feed.personScrolled()
        first.onHover(start)
        try #require(bar.isHidden)
        feed.personScrolled()
        second.onHover(end)
        #expect(bar.isHidden)
        _ = await events.next()
        #expect(!bar.isHidden)
        mark.performClick(nil)
        #expect(actions == [.mark("1", unread: false)])
    }

    @Test func resizingReflowsActivityWithoutReplacingTheSelectedRow() throws {
        let feed = ActivityFeedPane()
        feed.frame.size = CGSize(width: 800, height: 480)
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let row = ActivityFeedRow(
            id: "update", sender: "Kai", context: "Mention",
            preview: "Please check the release notes and add your feedback before the review.", time: "09:20")
        feed.show(ActivityFeedState(tabs: [.init(id: "all", title: "All")], selectedTab: "all", rows: [row]))
        feed.layoutSubtreeIfNeeded()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let originalIndex = try checkedRow(0, of: table.numberOfRows, "activity before resize")
        let original = try #require(table.rowView(atRow: originalIndex, makeIfNecessary: true))
        let height = original.frame.height

        feed.setFrameSize(CGSize(width: 320, height: 480))
        feed.layoutSubtreeIfNeeded()

        #expect(table.selectedRow == 0)
        let resizedIndex = try checkedRow(0, of: table.numberOfRows, "activity after resize")
        #expect(table.rowView(atRow: resizedIndex, makeIfNecessary: false) === original)
        #expect(original.frame == table.rect(ofRow: 0))
        #expect(original.frame.height > height)
        #expect(original.frame.width == 320)
    }

    @Test(arguments: [ActivityFeedDensity.detailed, .dense], [CGFloat(1), CGFloat(1.35)])
    func mentionPillsTrackTheTextBaselineAndDistinguishTheCurrentAccount(_ density: ActivityFeedDensity, scale: CGFloat) throws {
        let preview = "@Alex Rivera and @Alex Rivera"
        let text = preview as NSString
        let row = ActivityFeedRow(
            id: "mentions", sender: "Kai", context: "", preview: preview,
            pills: [
                .init(range: text.range(of: "@Alex Rivera"), isOwnMention: false),
                .init(range: text.range(of: "@Alex Rivera", options: .backwards), isOwnMention: true),
            ], time: "09:20")
        var style = ActivityFeedStyle.system
        style.scale = scale
        style.pillFill = .red
        style.ownMentionFill = .green
        style.link = .cyan
        style.ownMentionText = .magenta
        let font = style.font(15)
        let expectedHeight = 2 * (font.ascender - font.descender + 2)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 560, height: 100), appearance: .dark) { _ in
            let view = ActivityNotificationRowView()
            view.show(row, density: density, style: style, cleared: false, selecting: false, focused: false) { _ in }
            return view
        })

        var otherFill = IndexSet()
        var ownFill = IndexSet()
        var otherText = IndexSet()
        var ownText = IndexSet()
        for y in 0..<bitmap.pixelsHigh {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { continue }
                let red = color.redComponent > 0.9
                let green = color.greenComponent > 0.9
                let blue = color.blueComponent > 0.9
                switch (red, green, blue) {
                case (true, false, false): otherFill.insert(y)
                case (false, true, false): ownFill.insert(y)
                case (false, true, true): otherText.insert(y)
                case (true, false, true): ownText.insert(y)
                default: break
                }
            }
        }

        for (fill, text) in [(otherFill, otherText), (ownFill, ownText)] {
            let first = try #require(fill.first)
            let last = try #require(fill.last)
            let top = try #require(text.first) - first
            let bottom = last - (try #require(text.last))
            #expect(abs(CGFloat(last - first + 1) - expectedHeight) <= 2)
            #expect(top >= 0 && bottom >= 0)
            #expect(bottom <= top + 2, "Top and bottom padding at 2×: \(top), \(bottom)")
        }
        #expect(ownFill == otherFill)
    }

    private func image(_ symbol: String) -> NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
}
