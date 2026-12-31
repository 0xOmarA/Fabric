import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricUI
import Testing

/// The member hover card over a message's picture (`TimelineHoverPreview`): resting on the picture for the preview
/// delay asks the app for the card, leaving first asks for nothing, and the card's buttons follow whose it is.
///
/// The delays are the injected `schedule`, so no test waits on a clock.
@MainActor
@Suite(.serialized)
struct TimelineHoverPreviewTests {
    /// The timeline the pictures are in.
    static let timeline = TimelineKey(account: try! AccountKey("0123456789abcdef0123456789abcdef"), room: try! RoomId("!room:fabric.test"), thread: .main)
    /// The person whose picture it is.
    static let zoe = try! UserId("@zoe:fabric.test")

    /// A hover card whose delays wait until `passDelays`, and the people it was asked to show.
    @MainActor
    final class Scene {
        let cards = TimelineHoverPreview.shared
        let picture = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        var waits: [@MainActor () -> Void] = []
        var revealed: [MentionTarget] = []
        let originalSchedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
        let originalReveal: (@MainActor (TimelineHoverPreview.Request, NSView) -> Void)?

        init() {
            originalSchedule = cards.schedule
            originalReveal = cards.reveal
            cards.close()
            cards.schedule = { [unowned self] _, action in self.waits.append(action) }
            cards.reveal = { [unowned self] request, _ in self.revealed.append(request.target) }
        }

        /// Every delay asked for so far passes.
        func passDelays() {
            let due = waits
            waits = []
            for action in due { action() }
        }

        func close() {
            cards.close()
            cards.reveal = originalReveal
            cards.schedule = originalSchedule
        }
    }

    static func card(_ content: ProfileCardContent) -> ProfileCardController {
        let card = ProfileCardController(content: content, hover: true) { _ in }
        _ = card.view
        return card
    }

    /// Resting on the picture asks for its person's card once the delay has passed.
    @Test func restingOnThePictureAsksForTheCardAfterTheDelay() {
        let scene = Scene()
        defer { scene.close() }

        scene.cards.rest(on: scene.picture, target: .user(Self.zoe), in: Self.timeline, anchor: scene.picture.bounds, alignLeading: true)
        let early = scene.revealed
        scene.passDelays()

        #expect(early.isEmpty, "the card was asked for before the delay")
        #expect(scene.revealed == [.user(Self.zoe)])
    }

    /// Leaving the picture before the delay has passed asks for nothing.
    @Test func leavingFirstAsksForNothing() {
        let scene = Scene()
        defer { scene.close() }

        scene.cards.rest(on: scene.picture, target: .user(Self.zoe), in: Self.timeline, anchor: scene.picture.bounds, alignLeading: true)
        scene.cards.leave(scene.picture)
        scene.passDelays()
        scene.passDelays()

        #expect(scene.revealed.isEmpty)
        #expect(scene.cards.owner == nil)
    }

    /// Crossing a sender's picture and name in either direction doesn't dismiss
    /// the card or replace it under the pointer. Another row gets its own delay.
    @Test func crossingTheSenderKeepsOneCardInPlace() throws {
        let scene = Scene()
        defer { scene.close() }
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 500, height: 320), styleMask: .borderless, backing: .buffered, defer: true)
        let row = NSView(frame: CGRect(x: 0, y: 0, width: 500, height: 64))
        window.contentView?.addSubview(row)
        let photo = SenderTargetView(frame: CGRect(x: 12, y: 12, width: 36, height: 36))
        let name = SenderTargetView(frame: CGRect(x: 56, y: 12, width: 80, height: 20))
        let otherRow = SenderTargetView(frame: photo.frame)
        row.addSubview(photo)
        row.addSubview(name)
        window.contentView?.addSubview(otherRow)
        func enter(_ target: SenderTargetView) {
            scene.cards.rest(on: target, target: .user(Self.zoe), in: Self.timeline, anchor: target.bounds, alignLeading: true)
        }
        scene.cards.reveal = { [unowned scene] request, view in
            let card = NSViewController()
            card.view = NSView(frame: CGRect(x: 0, y: 0, width: 250, height: 120))
            scene.cards.show(card, for: request, over: view)
        }

        enter(photo)
        scene.passDelays()
        let card = try #require(scene.cards.popover)
        let frame = try #require(card.panel?.frame)
        scene.cards.leave(photo)
        enter(name)
        enter(name)
        scene.passDelays()

        #expect(scene.cards.popover === card && card.panel?.frame == frame)
        #expect(scene.cards.owner === name)
        enter(photo)
        scene.cards.leave(name)
        scene.passDelays()
        #expect(scene.cards.popover === card && scene.cards.owner === photo)
        enter(otherRow)
        #expect(!scene.cards.isShown && scene.cards.owner === otherRow)
    }

    @Test func crossingOneSenderWithoutStoppingDoesNotShowAPreview() throws {
        let scene = Scene()
        defer { scene.close() }
        func move(to x: CGFloat) {
            scene.cards.rest(on: scene.picture, target: .user(Self.zoe), in: Self.timeline, anchor: scene.picture.bounds,
                             alignLeading: true, at: CGPoint(x: x, y: 12))
        }
        move(to: 2)
        let first = try #require(scene.waits.first)
        move(to: 20)
        first()
        #expect(scene.revealed.isEmpty)
        let second = try #require(scene.waits.last)
        move(to: 21)
        second()
        #expect(scene.revealed == [.user(Self.zoe)])
    }

    /// Moving between two pills of the same message invalidates the earlier request.
    @Test func movingBetweenMentionsOnlyRevealsTheCurrentTarget() throws {
        let scene = Scene()
        defer { scene.close() }
        let room = MentionTarget.room(.alias(try RoomAlias("#build:fabric.test")), via: [])
        let next = CGRect(x: 40, y: 0, width: 30, height: 16)
        scene.cards.rest(on: scene.picture, target: .user(Self.zoe), in: Self.timeline, anchor: scene.picture.bounds, alignLeading: false)
        scene.cards.rest(on: scene.picture, target: room, in: Self.timeline, anchor: next, alignLeading: false)
        scene.cards.rest(on: scene.picture, target: room, in: Self.timeline, anchor: next, alignLeading: false)
        #expect(scene.waits.count == 2)
        scene.passDelays()
        #expect(scene.revealed == [room])
    }

    /// The user's own card offers Set a status and Upload Photo and names no user ID; anyone else's offers Message alone.
    @Test func theButtonsFollowWhoseCardItIs() throws {
        let own = ProfileCardContent(
            name: "Omar", userID: "@omar:fabric.test", avatar: .person("@omar:fabric.test"), isVerified: false, presence: .online, status: nil,
            localTime: nil, offersMessage: false, isYou: true, role: "Admin")
        let other = ProfileCardContent(
            name: "Zoe", userID: "@zoe:fabric.test", avatar: .person("@zoe:fabric.test"), isVerified: false, presence: .away, status: nil,
            localTime: nil, offersMessage: true)

        let ownCard = Self.card(own)
        let otherCard = Self.card(other)

        #expect(ownCard.buttons.map(\.command) == [.setStatus, .uploadPhoto])
        #expect(otherCard.buttons.map(\.command) == [.message])
        #expect(ownCard.photoTop > otherCard.photoTop, "the role strip did not push the photo down")
        otherCard.view.layoutSubtreeIfNeeded()
        let action = otherCard.buttons[0]
        let address = try #require(otherCard.view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == other.userID })
        #expect(!address.isHidden && address.isSelectable)
        #expect(address.frame.maxX < action.frame.minX)
        #expect(otherCard.view.bounds.contains(action.frame))
        #expect(action.frame.width >= action.intrinsicContentSize.width)
    }
}
