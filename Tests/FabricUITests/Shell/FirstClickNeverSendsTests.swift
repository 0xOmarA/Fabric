import AppKit
import FabricAPI
import FabricCore
import FabricProtocol
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import Testing
@testable import FabricUI

/// A first click from another app never does something other people see at once (the lead's decision of 2026-11-13
/// 21:44), with one exception. In a window of each control's own, the view the window's hit test finds at the middle of
/// each control is that control: a profile's Call, a join request's Approve and Decline, and the forms' Join, Join All,
/// Ask to Join and Send Request answer `acceptsFirstMouse(for:)` with false, so that click only brings the window
/// forward, while a neighbour that does nothing others see (the profile's ⋮ and Message, the call options, the sheet's
/// Favourite, Load More, Cancel) answers true. The incoming call's Join and Not Now are the exception and answer true.
/// No mouse-down is sent: a real one starts AppKit's tracking loop. Each refusal fails without its override in
/// `FirstClick.swift`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FirstClickNeverSendsTests {
    /// A flipped content view, as the main window's `FieldView` is.
    final class FlippedHost: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// What the window's hit test finds at the middle of a control, and whether that view takes the first click there.
    struct Answer: CustomStringConvertible {
        let name: String
        let hitIsTheControl: Bool
        let takesFirstClick: Bool

        var description: String {
            "\(name): hit \(hitIsTheControl ? "itself" : "another view"), first click \(takesFirstClick ? "taken" : "not taken")"
        }

        /// The control is the hit target and refuses the first click.
        var refuses: Bool {
            hitIsTheControl && !takesFirstClick
        }

        /// The control is the hit target and takes the first click.
        var takes: Bool {
            hitIsTheControl && takesFirstClick
        }
    }

    /// The window's answer for a click at the middle of `view`.
    static func answer(_ name: String, _ view: NSView) -> Answer {
        let frame = view.convert(view.bounds, to: nil)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard case .view(let hit) = view.windowHit(at: point) else {
            return Answer(name: name, hitIsTheControl: false, takesFirstClick: false)
        }
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: FormKit.window(of: view)?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
        return Answer(name: name, hitIsTheControl: hit === view, takesFirstClick: hit.acceptsFirstMouse(for: event))
    }

    /// A window, never shown, whose flipped content view is `size`.
    static func window(_ size: CGSize) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = FlippedHost(frame: CGRect(origin: .zero, size: size))
        window.contentView = host
        return (window, host)
    }

    /// A window, never shown, whose content is `controller`'s view at `size`.
    static func window(_ controller: NSViewController, _ size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    /// Every view of type `T` under `root`, in drawing order.
    static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else {
            return []
        }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// A profile showing `buttons`.
    static func profile(_ buttons: [ProfileButton]) -> ProfileBodyView {
        ProfileBodyView(
            content: ProfileContent(
                context: .person("Alice Chen"), photo: .defaultAvatar(userID: "@alice:example.org"), name: "Alice Chen", userID: "@alice:example.org",
                isVerified: false, presence: nil, status: nil, localTime: nil, buttons: buttons, cards: []),
            inset: 14
        ) { _ in }
    }

    @Test func aProfilesCallAndARequestsApproveAndDeclineDoNotTakeTheFirstClick() throws {
        // Arrange
        let (window, host) = Self.window(CGSize(width: 900, height: 700))
        let panel = Self.profile([.call(.menu(.enabled)), .overflow])
        panel.frame = CGRect(x: 0, y: 0, width: 432, height: 600)
        let page = Self.profile([.message, .overflow])
        page.frame = CGRect(x: 440, y: 0, width: 432, height: 600)
        let requests = DetailsRequestButtons()
        requests.show(DetailsRequestAnswers(approve: true, decline: true), name: "Bob")
        let row = NSView(frame: CGRect(x: 40, y: 620, width: 400, height: 40))
        row.addSubview(requests)
        let favourite = DetailsPillButton(symbol: .star, title: nil)
        favourite.frame = CGRect(x: 500, y: 626, width: 40, height: 28)
        for view in [panel, page, row, favourite] as [NSView] {
            host.addSubview(view)
        }
        panel.layoutSubtreeIfNeeded()
        page.layoutSubtreeIfNeeded()
        _ = requests.place(trailing: 400, rowHeight: 40)
        let split = try #require(panel.callSplit)
        let overflow = try #require(panel.buttons.last)
        let message = try #require(page.buttons.first)

        // Act
        let refusing = [Self.answer("Call", split.call), Self.answer("Approve", requests.approve), Self.answer("Decline", requests.decline)]
        let taking = [
            Self.answer("call options", split.chevron), Self.answer("the profile's ⋮", overflow), Self.answer("Message", message),
            Self.answer("Favourite", favourite),
        ]
        window.close()

        // Assert
        #expect(refusing.filter { !$0.refuses }.isEmpty, "\(refusing)")
        #expect(taking.filter { !$0.takes }.isEmpty, "\(taking)")
    }

    /// A space child named `name` offering what `rule` offers.
    static func child(_ name: String, rule: JoinRule?) throws -> SpaceChild {
        SpaceChild(
            id: try RoomId("!\(name):example.org"), name: UserText(name), topic: nil, memberCount: 3, isSpace: false, joined: false, joinRule: rule,
            allowedRooms: [])
    }

    @Test func theFormsJoinButtonsDoNotTakeTheFirstClickAndTheirNeighboursDo() async throws {
        // Arrange
        let children = [try Self.child("alpha", rule: nil), try Self.child("knock", rule: .knock)]
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: children, nextBatch: "more")) }
        let model = SpaceExplorerModel(space: try RoomId("!fabric:example.org"), browser: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let browser = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        browser.view.frame = CGRect(x: 0, y: 0, width: 820, height: 640)
        await model.settled()
        let browserWindow = Self.window(browser, CGSize(width: 820, height: 640))
        let room = JoinSheetRoom(id: "!knock:example.org", name: "Knock Club", address: "#knock:example.org", memberCount: 38)
        let joining = JoinSheetController(room: room, asking: false) { _ in }
        let joinWindow = Self.window(joining, CGSize(width: 440, height: 240))
        let asking = JoinSheetController(room: room, asking: true) { _ in }
        let askWindow = Self.window(asking, CGSize(width: 440, height: 320))
        let request = AskToJoinPopoverController { _ in }
        let requestWindow = Self.window(request, CGSize(width: 320, height: 160))
        let titled = { (title: String, root: NSView) in Self.views(of: FormButton.self, in: root).filter { $0.title == title && !$0.isHiddenOrHasHiddenAncestor } }
        let rowJoin = try #require(titled(FormsCopy.join, browser.view).first)
        let rowAsk = try #require(titled(FormsCopy.askToJoin, browser.view).first)
        let joinAll = try #require(titled(FormsCopy.joinAll, browser.view).first)
        let loadMore = try #require(titled(FormsCopy.loadMore, browser.view).first)
        let sheetJoin = try #require(titled(FormsCopy.join, joining.view).first)
        let sheetAsk = try #require(titled(FormsCopy.askToJoin, asking.view).first)
        let cancel = try #require(titled(FormsCopy.cancel, joining.view).first)
        let send = try #require(request.sendButton)

        // Act
        let refusing = [
            Self.answer("a row's Join", rowJoin), Self.answer("a row's Ask to Join", rowAsk), Self.answer("Join All", joinAll),
            Self.answer("the join sheet's Join", sheetJoin), Self.answer("the join sheet's Ask to Join", sheetAsk), Self.answer("Send Request", send),
        ]
        let taking = [Self.answer("Load More", loadMore), Self.answer("Cancel", cancel)]
        [browserWindow, joinWindow, askWindow, requestWindow].forEach { $0.close() }

        // Assert
        #expect(refusing.filter { !$0.refuses }.isEmpty, "\(refusing)")
        #expect(taking.filter { !$0.takes }.isEmpty, "\(taking)")
    }

    @Test func theLocationSheetsSendLocationDoesNotTakeTheFirstClickAndItsCancelDoes() throws {
        // Arrange
        let question = PromptQuestion(title: L10n.locationConfirmTitle(conversation: "Design review"), detail: "", confirm: L10n.locationSend(), cancel: FormsCopy.cancel)
        let sheet = PromptSheet(question: question, fields: [(L10n.locationDescription(), FormTextBox(placeholder: ""))])
        let window = Self.window(sheet, CGSize(width: 440, height: 260))
        let send = try #require(sheet.confirmButton)
        let cancel = try #require(Self.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.cancel })

        // Act
        let answers = (send: Self.answer("Send Location", send), cancel: Self.answer("Cancel", cancel))
        window.close()

        // Assert
        #expect(answers.send.refuses, "\(answers.send)")
        #expect(answers.cancel.takes, "\(answers.cancel)")
    }

    @Test func theIncomingCallsJoinAndNotNowTakeTheFirstClick() throws {
        // Arrange
        let ring = RingMirrorPanel(
            content: RingMirrorContent(CallFacts.test(.incoming, media: .voice, session: nil)), name: UserText("Ben Ortiz"),
            face: .defaultAvatar(userID: "@ben:example.org")
        ) { _ in }
        ring.row.layoutSubtreeIfNeeded()
        let accept = try #require(ring.row.button(for: .answer))
        let decline = try #require(ring.row.button(for: .decline))

        // Act
        let answers = [Self.answer("Join", accept), Self.answer("Not Now", decline)]
        ring.panel.close()

        // Assert
        #expect(answers.filter { !$0.takes }.isEmpty, "\(answers)")
    }
}
