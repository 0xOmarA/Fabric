import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import QuartzCore
import Synchronization

/// The first view of a given type within the rendered call stage.
@MainActor
func renderedCallSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
    if let view = root as? View { return view }
    return root.subviews.lazy.compactMap { renderedCallSubview(type, in: $0) }.first
}

/// One request the call surfaces made of the call machinery.
enum RecordedAction: Equatable, Sendable {
    /// `answer(in:)`.
    case answer(RoomId)
    /// `decline(in:)`.
    case decline(RoomId)
    /// `hangUp(in:)`.
    case hangUp(RoomId)
    /// `setMute(_:_:in:)`.
    case setMute(LocalTrackKind, MuteState, RoomId)
    /// `setHold(_:in:)`.
    case setHold(Bool, RoomId)
    /// A keypad tone.
    case sendTone(DialTone, RoomId)
    /// `turnOnCamera(in:)`.
    case turnOnCamera(RoomId)
    /// `setSharing(_:in:)`.
    case setSharing(Bool, RoomId)
    /// `callBack(in:)`.
    case callBack(RoomId)
}

/// Call actions that record every request in order and let a test wait for the next ones on a stream, so no
/// test sleeps for a press to arrive.
@MainActor
final class RecordingActions: CallActions {
    /// The requests, as they arrive.
    private let requests: AsyncStream<RecordedAction>
    /// The producing side.
    private let sink: AsyncStream<RecordedAction>.Continuation

    /// A recorder with nothing recorded.
    init() {
        (requests, sink) = AsyncStream.makeStream(of: RecordedAction.self)
    }

    /// The next `count` requests, waiting for them to arrive.
    func next(_ count: Int) async -> [RecordedAction] {
        var received: [RecordedAction] = []
        guard count > 0 else {
            return received
        }
        for await action in requests {
            received.append(action)
            if received.count == count {
                break
            }
        }
        return received
    }

    func answer(_ call: CallKey, withCamera: Bool) async {
        sink.yield(.answer(call.room))
    }

    func decline(in room: RoomId) async {
        sink.yield(.decline(room))
    }

    func hangUp(in room: RoomId) async {
        sink.yield(.hangUp(room))
    }

    /// Records a mute change.
    func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async {
        sink.yield(.setMute(track, state, room))
    }

    /// How every hold or resume ends, as the call's negotiation would end it.
    var holdAnswer = MediaChangeOutcome.changed

    /// Records a hold or resume and answers `holdAnswer`.
    func setHold(_ held: Bool, in room: RoomId) async -> MediaChangeOutcome {
        sink.yield(.setHold(held, room))
        return holdAnswer
    }

    /// What the call's media says of tones when the more menu asks again; nil tells nothing.
    var keypadNow: KeypadAvailability?

    /// An optional held capability reply used to exercise the menu's waiting state.
    var readKeypad: (() async -> KeypadAvailability?)?
    /// How many times More asked the current call about a keypad.
    private(set) var keypadReadCount = 0

    /// Answers when the test releases its held capability or from the latest known value.
    func recheckKeypad(in room: RoomId) async -> KeypadAvailability? {
        keypadReadCount += 1
        if let readKeypad { return await readKeypad() }
        return keypadNow
    }

    /// What the call answers to the next keypad tones, in order; it takes every tone after these.
    var toneOutcomes: [ToneOutcome] = []

    /// Records a keypad tone and answers the next of `toneOutcomes`.
    func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome {
        sink.yield(.sendTone(tone, room))
        return toneOutcomes.isEmpty ? .taken : toneOutcomes.removeFirst()
    }

    /// How every Turn On Camera ends.
    var cameraAnswer = MediaChangeOutcome.changed

    /// Records Turn On Camera and answers `cameraAnswer`.
    func turnOnCamera(in room: RoomId) async -> MediaChangeOutcome {
        sink.yield(.turnOnCamera(room))
        return cameraAnswer
    }

    /// How every share request ends, as the app's picker and share would end it.
    var shareAnswer = ShareChange.done

    /// Records a share starting or stopping and answers `shareAnswer`.
    func setSharing(_ sharing: Bool, in room: RoomId) async -> ShareChange {
        sink.yield(.setSharing(sharing, room))
        return shareAnswer
    }

    /// How every Call Back ends.
    var callBackAnswer = CallBackOutcome.placed
    /// The number of placements the ended window requested.
    private(set) var callBackCount = 0

    /// Records Call Back and answers `callBackAnswer`.
    func callBack(in room: RoomId) async -> CallBackOutcome {
        callBackCount += 1
        sink.yield(.callBack(room))
        return callBackAnswer
    }
}

/// Call actions that pass every request on to `inner` and record it once `inner` has returned, so a test awaits the
/// end of the request a press started (the registry's last effect of a hang-up) instead of polling the registry.
@MainActor
final class CompletingActions: CallActions {
    /// The actions every request goes to.
    private let inner: any CallActions
    /// The requests `inner` returned from, in order.
    private let finished: AsyncStream<RecordedAction>
    /// The producing side.
    private let sink: AsyncStream<RecordedAction>.Continuation

    init(_ inner: any CallActions) {
        self.inner = inner
        (finished, sink) = AsyncStream.makeStream(of: RecordedAction.self)
    }

    /// The next `count` requests that `inner` returned from, waiting for them.
    func completed(_ count: Int) async -> [RecordedAction] {
        var received: [RecordedAction] = []
        guard count > 0 else {
            return received
        }
        for await action in finished {
            received.append(action)
            if received.count == count {
                break
            }
        }
        return received
    }

    /// Answers through `inner`, then records it.
    func answer(_ call: CallKey, withCamera: Bool) async {
        await inner.answer(call, withCamera: withCamera)
        sink.yield(.answer(call.room))
    }

    /// Declines through `inner`, then records it.
    func decline(in room: RoomId) async {
        await inner.decline(in: room)
        sink.yield(.decline(room))
    }

    /// Hangs up through `inner`, then records it.
    func hangUp(in room: RoomId) async {
        await inner.hangUp(in: room)
        sink.yield(.hangUp(room))
    }

    /// Mutes or unmutes through `inner`, then records it.
    func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async {
        await inner.setMute(track, state, in: room)
        sink.yield(.setMute(track, state, room))
    }

    /// Holds or resumes through `inner`, then records it.
    func setHold(_ held: Bool, in room: RoomId) async -> MediaChangeOutcome {
        let outcome = await inner.setHold(held, in: room)
        sink.yield(.setHold(held, room))
        return outcome
    }

    /// Sends a keypad tone through `inner`, then records it.
    func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome {
        let outcome = await inner.sendTone(tone, in: room)
        sink.yield(.sendTone(tone, room))
        return outcome
    }

    /// Turns the camera on through `inner`, then records it.
    func turnOnCamera(in room: RoomId) async -> MediaChangeOutcome {
        let outcome = await inner.turnOnCamera(in: room)
        sink.yield(.turnOnCamera(room))
        return outcome
    }

    /// Starts or stops a share through `inner`, then records it.
    func setSharing(_ sharing: Bool, in room: RoomId) async -> ShareChange {
        let outcome = await inner.setSharing(sharing, in: room)
        sink.yield(.setSharing(sharing, room))
        return outcome
    }

    /// Calls back through `inner`, then records it.
    func callBack(in room: RoomId) async -> CallBackOutcome {
        let outcome = await inner.callBack(in: room)
        sink.yield(.callBack(room))
        return outcome
    }
}

/// Call surfaces that draw nothing and record what the window told the engine about its visibility.
@MainActor
final class QuietSurfaces: CallVideoSurfaces {
    /// The sampling requests in order.
    private(set) var sampling: [SamplingRequest] = []

    /// A recorder with nothing recorded.
    init() {}

    /// No remote picture.
    func remoteVideo(for session: MediaSessionID) -> NSView? {
        nil
    }

    /// A preview can arrive after voice media was established.
    var camera: CALayer?
    func localPreview(for session: MediaSessionID) -> CALayer? {
        camera
    }

    var share: CALayer?
    func screenPreview(for session: MediaSessionID) -> CALayer? {
        share
    }

    /// Records the request.
    func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID) {
        sampling.append(SamplingRequest(visibility: visibility, session: session))
    }
}

/// One sampling request.
struct SamplingRequest: Equatable {
    /// Whether the window was visible.
    let visibility: WindowVisibility
    let session: MediaSessionID
}

/// A menu presenter that records the menus it was asked to open and opens none.
@MainActor
final class RecordingMenus: MenuPresenting {
    /// The titles of every item of every menu shown, with the item's check state.
    private(set) var shown: [[MenuEntry]] = []
    /// The menus shown, in order.
    private(set) var menus: [NSMenu] = []

    /// The menus as they are shown, for a test that waits for the next one.
    private let arrivals: AsyncStream<[MenuEntry]>
    /// The producing side.
    private let sink: AsyncStream<[MenuEntry]>.Continuation

    /// A recorder with nothing recorded.
    init() {
        (arrivals, sink) = AsyncStream.makeStream(of: [MenuEntry].self)
    }

    /// What each menu shown asks to hear when it closes, in order; a menu stays open until `close()`.
    private var closers: [@MainActor () -> Void] = []

    /// Records the menu, which stays open until `close()`.
    func show(_ menu: NSMenu, below anchor: NSView, closed: @escaping @MainActor () -> Void) {
        let entries = menu.items.map { MenuEntry(title: $0.title, isChecked: $0.state == .on, isEnabled: $0.isEnabled) }
        shown.append(entries)
        menus.append(menu)
        closers.append(closed)
        sink.yield(entries)
    }

    /// Closes the last menu shown that is still open, as picking an item or dismissing it does; false when none is.
    @discardableResult
    func close() -> Bool {
        guard let closed = closers.popLast() else {
            return false
        }
        closed()
        return true
    }

    /// The next menu shown, waiting for it (the more control asks the call's media before it opens its menu).
    func next() async -> [MenuEntry] {
        for await entries in arrivals {
            return entries
        }
        return []
    }

    /// Chooses the item titled `title` in the last menu shown, as a click on it does; false when it has none.
    func choose(_ title: String) -> Bool {
        guard let item = menus.last?.items.first(where: { $0.title == title }), let action = item.action else {
            return false
        }
        return NSApplication.shared.sendAction(action, to: item.target, from: item)
    }
}

/// One menu item as the recorder read it.
struct MenuEntry: Equatable {
    let title: String
    /// Whether the item is checked.
    let isChecked: Bool
    /// Whether the item can be chosen.
    let isEnabled: Bool
}

/// A camera listing that returns what the test gives it.
struct FixedCameras: CameraListing {
    let list: [CameraDescription]

    func cameras() -> [CameraDescription] {
        list
    }
}

/// An app activity the test flips by hand.
@MainActor
final class ManualActivity: AppActivitySource {
    /// Whether the app counts as frontmost.
    private(set) var current: AppActivity
    /// The observer the coordinator registered.
    private var observer: (@MainActor (AppActivity) -> Void)?
    /// The observation handed out.
    private var observation: ActivityObservation?

    /// A source that starts at `current`.
    init(_ current: AppActivity) {
        self.current = current
    }

    /// Remembers the observer.
    func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation {
        observer = onChange
        return ActivityObservation()
    }

    /// Changes the activity and tells the observer.
    func set(_ activity: AppActivity) {
        current = activity
        observer?(activity)
    }
}

/// Test identifiers; a literal that does not parse is a broken test.
enum CallIDs {
    /// The room `!<name>:example.org`.
    static func room(_ name: String) -> RoomId {
        do {
            return try RoomId("!\(name):example.org")
        } catch {
            preconditionFailure("test room names are valid: \(name)")
        }
    }

    /// The user `@<name>:example.org`.
    static func user(_ name: String) -> UserId {
        do {
            return try UserId("@\(name):example.org")
        } catch {
            preconditionFailure("test user names are valid: \(name)")
        }
    }

    /// The call `<name>`.
    static func call(_ name: String) -> CallID {
        do {
            return try CallID(name)
        } catch {
            preconditionFailure("test call names are valid: \(name)")
        }
    }
}

/// Facts for tests: a call in `room` at `stage` with the other side `alice`.
extension CallCapsuleContent {
    static var testCall: Self {
        Self(room: CallIDs.room("room"), name: UserText("Ava Chen"), duration: "1:02", status: "Mic on", sharing: false)
    }
}

extension CallFacts {
    /// A call of `media` in `room` at `stage`, with the given mute settings.
    static func test(
        _ stage: CallStage, media: FabricVoIP.CallMedia = .video, room: String = "room", microphone: MuteState = .unmuted,
        camera: MuteState = .unmuted, session: UInt64? = 1, streams: CallMediaFacts? = nil
    ) -> CallFacts {
        CallFacts(
            room: CallIDs.room(room), call: CallIDs.call("call-\(room)"), stage: stage, media: media,
            counterpart: .user(CallIDs.user("alice")), microphone: microphone, camera: camera,
            session: session.map(MediaSessionID.init), streams: streams ?? CallMediaFacts(cameraTrack: media == .video))
    }
}

/// The ink of an image: the size of the box holding its pixels at least a third opaque, drawn at four times its size,
/// in points; what a glyph measures on screen, where the image's own size adds the symbol's margins.
@MainActor
enum GlyphInk {
    /// The ink of `image`, zero for none.
    static func size(of image: NSImage?) -> CGSize {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return .zero
        }
        let scale: CGFloat = 4
        let big = NSSize(width: (image.size.width * scale).rounded(.up), height: (image.size.height * scale).rounded(.up))
        let drawn = NSImage(size: big, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        guard let data = drawn.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else {
            return .zero
        }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        let perPoint = CGFloat(width) / image.size.width
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.33 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else {
            return .zero
        }
        return CGSize(width: CGFloat(maxX - minX + 1) / perPoint, height: CGFloat(maxY - minY + 1) / perPoint)
    }
}
