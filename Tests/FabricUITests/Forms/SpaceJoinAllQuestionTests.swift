import AppKit
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricTestTime
@testable import FabricUI
import Testing

/// Join All in the space browser asks first (the lead's decision on the third audit's SB1): it loads every page of the
/// space, joining nothing, with a Cancel that stops the loading; then it asks "Join 11 rooms in Fabric?" with "People
/// in these rooms will see you join." and the rooms' names in a scrolling list, the rooms that take a request named
/// apart; Join joins exactly the rooms of the list and no knock is sent; a failure part-way says how many were joined and
/// which were not. Each page is laid out in a window of the browser's size, never shown.
@MainActor
@Suite(.serialized)
struct SpaceJoinAllQuestionTests {
    /// The browsed space.
    nonisolated static let space = try! RoomId("!fabric:example.org")
    /// The browser's size in the main window.
    static let size = CGSize(width: 820, height: 640)

    /// Join All on a space of two pages loads the second, joining nothing, then shows the question over the page: the
    /// count and the space in the title, who sees it, every room it would join in a list that scrolls past eight names,
    /// the room that takes a request named apart; until Join nothing is joined. Join then joins exactly the listed rooms,
    /// in order, sends no knock, and the card goes.
    @Test func joinAllLoadsEveryPageAsksAndJoinsOnlyTheListedRoomsOnJoin() async throws {
        // Arrange
        let second = (1...9).map { Self.child("later\($0)") }
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child("alpha"), Self.child("beta", joined: true), Self.child("door", rule: .knock)], nextBatch: "p2"))
                : .page(SpaceChildrenPage(children: [Self.child("gamma")] + second, nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        let window = Self.window(page)
        await model.settled()
        Self.apply(page)

        // Act
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        await model.settled()
        Self.apply(page)
        let card = try #require(page.question)
        let askedBeforeJoin = gateways.asked
        let words = Self.words(in: card)
        let names = card.names
        let list = try #require(card.list)
        let listScrolls = (list.documentView?.fittingSize.height ?? 0) > list.contentView.bounds.height
        let cardInside = page.view.bounds.contains(card.convert(card.bounds, to: page.view))
        let joinShown = card.joinButton.map { !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled } ?? false
        Self.press(card.joinButton)
        await model.settled()
        Self.apply(page)
        let pageWords = Self.words(in: page.view)
        window.close()

        // Assert
        let listed = ["alpha", "gamma"] + (1...9).map { "later\($0)" }
        #expect(askedBeforeJoin == ["children after -", "children after p2"])
        #expect(words.contains("Join 11 rooms in Fabric?"))
        #expect(words.contains(FormsCopy.joinAllSeen))
        #expect(words.contains(FormsCopy.joinAllLeavesAsking(["door"])))
        #expect(names == listed)
        #expect(listScrolls)
        #expect(cardInside && joinShown)
        #expect(gateways.asked.dropFirst(2) == listed.map { "join !\($0):example.org" }[...])
        #expect(!gateways.asked.contains { $0.hasPrefix("knock") })
        #expect(page.question == nil)
        #expect(pageWords.contains(RoomCopy.joinedAll(JoinAllReport(joined: 11, queued: 0))))
    }

    /// Joining the confirmed list reports the actual remaining count and gates room-level join actions.
    @Test func joinAllShowsRemainingRoomsAndGatesRowActions() async throws {
        // Arrange
        let first = Self.child("alpha")
        let second = Self.child("beta")
        let request = Self.child("door", rule: .knock)
        let firstJoin = Gate()
        let secondJoin = Gate()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [first, second, request], nextBatch: nil)) }
        script.join = { room in
            await (room == first.id ? firstJoin : secondJoin).wait()
            return .joined
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        let window = Self.window(page)
        defer { window.close() }
        await model.settled()
        Self.apply(page)
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        Self.apply(page)
        let confirm = try #require(page.question?.joinButton)

        // Act
        Self.press(confirm)
        await model.awaitHeld(at: firstJoin)
        Self.apply(page)
        let initial = Self.words(in: page.view)
        let enabledJoin = Self.button(FormsCopy.join, in: page.view)?.isEnabled == true
        let enabledAsk = Self.button(FormsCopy.askToJoin, in: page.view)?.isEnabled == true
        firstJoin.open()
        await model.awaitHeld(at: secondJoin)
        Self.apply(page)
        let midway = Self.words(in: page.view)
        secondJoin.open()
        await model.settled()
        Self.apply(page)
        let finished = Self.words(in: page.view)
        let askAfter = Self.button(FormsCopy.askToJoin, in: page.view)?.isEnabled == true

        // Assert
        #expect(initial.contains("Joining 2 more rooms…"))
        #expect(!enabledJoin && !enabledAsk)
        #expect(midway.contains("Joining 1 more room…"))
        #expect(!finished.contains("Joining 1 more room…"))
        #expect(finished.contains(RoomCopy.joinedAll(JoinAllReport(joined: 2, queued: 0))))
        #expect(askAfter)
    }

    /// The inline question takes focus and hides its covered page from VoiceOver, then restores both.
    @Test func joinAllQuestionHoldsTabAndRestoresThePriorKeyView() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("review")], nextBatch: nil)) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Design", topic: nil)
        let window = Self.window(page)
        defer { window.close() }
        await model.settled()
        Self.apply(page)
        let opener = try #require(Self.button(FormsCopy.joinAll, in: page.view))
        window.makeFirstResponder(opener)

        // Act
        Self.press(opener)
        Self.apply(page)
        let card = try #require(page.question)
        let held = page.questionHoldsFocus
        let join = try #require(card.joinButton)
        let startedOnCancel = window.firstResponder === card.cancelButton
        let visibleToAX = page.view.accessibilityChildren()?.compactMap { $0 as? NSView }
        let routedTab = page.routeQuestionKey(escape: false) && window.firstResponder === join
        let routedBackTab = page.routeQuestionKey(escape: false) && window.firstResponder === card.cancelButton
        let cancelled = page.routeQuestionKey(escape: true)
        Self.apply(page)

        // Assert
        #expect(held && startedOnCancel)
        #expect(visibleToAX == [card])
        #expect(routedTab && routedBackTab && cancelled)
        #expect(page.question == nil && !page.questionHoldsFocus)
        #expect(window.firstResponder === opener)
        #expect(!gateways.asked.contains { $0.hasPrefix("join ") })
    }

    /// Cancel while Join All loads the space's pages stops the loading: the card goes, nothing is joined, no further
    /// page is asked for, and the page that answers afterwards is thrown away, so the list still shows the first page.
    @Test func cancelWhileFindingEveryRoomJoinsNothingAndStopsLoading() async throws {
        // Arrange
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            guard after != nil else {
                return .page(SpaceChildrenPage(children: [Self.child("alpha")], nextBatch: "p2"))
            }
            await release.wait()
            return .page(SpaceChildrenPage(children: [Self.child("gamma")], nextBatch: "p3"))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        let window = Self.window(page)
        await model.settled()
        Self.apply(page)
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        await model.awaitHeld(at: release)
        Self.apply(page)
        let finding = try #require(page.question)
        let findingWords = Self.words(in: finding)

        // Act
        Self.press(finding.cancelButton)
        Self.apply(page)
        let afterCancel = page.question
        release.open()
        await model.settled()
        Self.apply(page)
        window.close()

        // Assert
        #expect(findingWords.contains(FormsCopy.findingEveryRoom("Fabric")))
        #expect(finding.joinButton == nil)
        #expect(afterCancel == nil)
        #expect(gateways.asked == ["children after -", "children after p2"])
        #expect(model.state.children.map(\.id) == [Self.child("alpha").id])
        #expect(model.state.activity == .idle)
        #expect(page.question == nil)
    }

    /// Cancel on the question, and Escape while it shows, join nothing; Escape takes the question down and leaves the page
    /// open.
    @Test func cancelAndEscapeOnTheQuestionJoinNothing() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("alpha"), Self.child("gamma")], nextBatch: nil)) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        var closed = 0
        page.close = { closed += 1 }
        let window = Self.window(page)
        await model.settled()
        Self.apply(page)

        // Act
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        Self.apply(page)
        let asked = page.question != nil
        page.cancelOperation(nil)
        Self.apply(page)
        let afterEscape = page.question
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        Self.apply(page)
        Self.press(page.question?.cancelButton)
        await model.settled()
        Self.apply(page)
        window.close()

        // Assert
        #expect(asked)
        #expect(afterEscape == nil)
        #expect(closed == 0)
        #expect(page.question == nil)
        #expect(gateways.asked == ["children after -"])
        #expect(model.state.joined.isEmpty)
    }

    /// A join that fails part-way through is named, with how many rooms were joined and the one that did not answer in
    /// time.
    @Test func aFailurePartWaySaysHowManyJoinedAndWhichWereNot() async throws {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: ["alpha", "beta", "gamma", "delta"].map { Self.child($0) }, nextBatch: nil)) }
        script.join = { room in
            room.rawValue.hasPrefix("!beta") ? .failed(.connection(.serverUnavailable)) : room.rawValue.hasPrefix("!gamma") ? .queued : .joined
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: time.timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        let window = Self.window(page)
        await model.settled()
        Self.apply(page)

        // Act
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        Self.apply(page)
        Self.press(page.question?.joinButton)
        await model.settled()
        Self.apply(page)
        let words = Self.words(in: page.view)
        window.close()

        // Assert
        let report = JoinAllReport(joined: 2, queued: 1, failed: ["beta"])
        #expect(model.state.notice == .joinedAll(report))
        #expect(RoomCopy.joinedAll(report) == "Joined 2 rooms. 1 more will be joined shortly. Couldn't join beta.")
        #expect(words.contains(RoomCopy.joinedAll(report)))
    }

    /// A space whose rooms all take a request asks nothing and says there is nothing to join without asking.
    @Test func nothingToJoinAsksNothing() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child("alpha")], nextBatch: "p2"))
                : .page(SpaceChildrenPage(children: [Self.child("door", rule: .knock)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()
        model.join(Self.child("alpha"))
        await model.settled()

        // Act
        model.joinAll()
        await model.settled()

        // Assert
        #expect(model.state.notice == .nothingToJoin)
        #expect(model.state.activity == .idle)
        #expect(gateways.asked == ["children after -", "join !alpha:example.org", "children after p2"])
    }

    /// The question's Join joins rooms, so a click that only brings the window forward never presses it; its Cancel
    /// takes that click. A server that answers pages that add no room ends the loading, so the question is asked.
    @Test func theQuestionsJoinRefusesTheFirstClickAndARepeatingServerEndsTheLoading() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("alpha")], nextBatch: "again")) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        let window = Self.window(page)
        await model.settled()
        Self.apply(page)

        // Act
        Self.press(Self.button(FormsCopy.joinAll, in: page.view))
        await model.settled()
        Self.apply(page)
        let card = try #require(page.question)
        let joinTakes = (card.joinButton as NSView?)?.acceptsFirstMouse(for: nil)
        let cancelTakes = (card.cancelButton as NSView).acceptsFirstMouse(for: nil)
        window.close()

        // Assert
        #expect(card.names == ["alpha"])
        #expect(gateways.asked == ["children after -", "children after again"])
        #expect(joinTakes == false)
        #expect(cancelTakes)
    }

    // MARK: Helpers

    /// A child named `name`, public unless `rule` says otherwise.
    nonisolated static func child(_ name: String, joined: Bool = false, rule: JoinRule? = nil) -> SpaceChild {
        SpaceChild(id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, memberCount: 3, isSpace: false, joined: joined, joinRule: rule)
    }

    /// A window, never shown, of the browser's size holding `page`.
    static func window(_ page: NSViewController) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        page.view.frame = CGRect(origin: .zero, size: size)
        apply(page)
        return window
    }

    /// Runs the controller's constraint pass, where it draws its model's state, and lays it out.
    static func apply(_ controller: NSViewController) {
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
    }

    /// Presses `button` as a click would: its action reaches its target.
    static func press(_ button: NSButton?) {
        guard let button, let action = button.action else {
            Issue.record("no button to press")
            return
        }
        _ = NSApplication.shared.sendAction(action, to: button.target, from: button)
    }

    /// The shown form button titled `title` under `root`.
    static func button(_ title: String, in root: NSView) -> FormButton? {
        views(of: FormButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Every view of `type` under `root`, in order.
    static func views<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var found: [T] = []
        func walk(_ view: NSView) {
            if let match = view as? T {
                found.append(match)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The words shown under `root`: labels and button titles of views not hidden.
    static func words(in root: NSView) -> [String] {
        root.layoutSubtreeIfNeeded()
        var words: [String] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else {
                return
            }
            if let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty {
                words.append(field.stringValue)
            } else if let button = view as? NSButton, !button.title.isEmpty {
                words.append(button.title)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return words
    }
}
