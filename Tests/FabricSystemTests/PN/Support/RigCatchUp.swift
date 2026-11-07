import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestServer
import Foundation

/// An account of a `HostRig` with the rooms and counterparts of PN's catch-up scenarios (PN 1.3.4, 1.7.5, 1.7.7;
/// PN-S5, PN-S6 to PN-S6c, PN-S43, PN-S52), on the in-process server: bob sends, carol is the third member of every
/// group room, and the account's other device (`otherDevice`, Alice's second session) joins rooms and reads them
/// elsewhere. Every message is a request the rig sees as a stimulus, the owner runs the production host on its manual
/// clocks, and every read of the shared notification center or the store follows a settle, so a test reads the owner's
/// final word with no wall-clock wait.
struct CatchUpRig: Sendable {
    /// The rig.
    let rig: HostRig
    /// The account's owner.
    let owner: RigHost
    /// The account.
    let account: RigAccount
    /// The sender.
    let bob: InProcessPeer
    /// The sender's user, device and token at the server, for the calls `InProcessPeer` has no step for.
    let bobAccount: ModelAccount
    /// The third member of every group room.
    let carol: InProcessPeer
    /// The account's other device: it joins rooms for the account and reads them elsewhere.
    let otherDevice: InProcessPeer
    /// The other device's user, device and token at the server.
    let otherAccount: ModelAccount

    /// Launches a member in `role` that signs in and owns a fresh account, with bob, carol and the account's other
    /// device registered; returns once the rig settled.
    static func make(in rig: HostRig, role: HostRole) async throws -> CatchUpRig {
        IdleServer.answer(rig.server)
        let owner = try await rig.launch(role)
        return try await make(in: rig, signingInThrough: owner)
    }

    /// Signs a fresh account in through `owner` (launched by the caller, after any member that stands by) and waits
    /// for `owner` to own it, with bob, carol and the account's other device registered; returns once the rig
    /// settled. The caller has given the server `IdleServer`'s answers before launching anything.
    static func make(in rig: HostRig, signingInThrough owner: RigHost) async throws -> CatchUpRig {
        try await make(in: rig, signingIn: try rig.model.registerUser("alice"), through: owner)
    }

    /// `make(in:signingInThrough:)` for `user`, registered at the server already (with what the test wrote for it, such
    /// as push rules, before the sign-in).
    static func make(in rig: HostRig, signingIn user: ModelAccount, through owner: RigHost) async throws -> CatchUpRig {
        let account = try await rig.signIn(user, through: owner)
        _ = try await owner.waitForOwning(account.key)
        let bobAccount = try rig.model.registerUser("bob")
        let bob = try InProcessPeer(connection: rig.server, account: bobAccount)
        let carol = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("carol"))
        let otherAccount = try rig.model.addDevice(for: account.user)
        let otherDevice = try InProcessPeer(connection: rig.server, account: otherAccount)
        try await rig.time.settle()
        return CatchUpRig(
            rig: rig, owner: owner, account: account, bob: bob, bobAccount: bobAccount, carol: carol, otherDevice: otherDevice,
            otherAccount: otherAccount)
    }

    /// `count` unencrypted group rooms bob made, which the account (through its other device) and carol joined;
    /// returns once the rig settled with the owner holding every join.
    func groupRooms(_ count: Int) async throws -> [RoomId] {
        try await rooms(count, inviting: [account.user.userId, carol.userId]) { room in
            try await carol.join(room)
        }
    }

    /// `count` unencrypted rooms of bob and the account only (two members, which a catch-up ranks first), joined
    /// through the account's other device; returns once the rig settled.
    func pairRooms(_ count: Int) async throws -> [RoomId] {
        try await rooms(count, inviting: [account.user.userId]) { _ in }
    }

    /// `count` unencrypted rooms bob made inviting `invitees`, which the account's other device joined and `complete`
    /// finished; the account's `/sync`s are held meanwhile, so its owner receives every room in one response instead
    /// of one per write. Returns once the rig settled.
    private func rooms(_ count: Int, inviting invitees: [UserId], complete: (RoomId) async throws -> Void) async throws -> [RoomId] {
        rig.model.holdSyncs(of: account.user)
        var rooms: [RoomId] = []
        for _ in 0..<count {
            let room = try await bob.createRoom(inviting: invitees, encrypted: false)
            try await otherDevice.join(room)
            try await complete(room)
            rooms.append(room)
        }
        rig.model.releaseSyncs(of: account.user)
        try await rig.time.settle()
        return rooms
    }

    /// The store of the account.
    var store: StoreRows {
        StoreRows(file: rig.root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory))
    }

    /// The root's notification center as it stands now (read after a settle).
    func center() throws -> CenterState {
        try owner.member.environment.center.state()
    }

    /// The event adds of each of `texts` that has any, by text.
    func eventAdds(byText texts: [String]) throws -> [String: [CenterAdd]] {
        let events = try center().adds.filter { $0.kind == .event }
        var found: [String: [CenterAdd]] = [:]
        for text in texts {
            let matching = events.filter { $0.text.contains(text) }
            if !matching.isEmpty {
                found[text] = matching
            }
        }
        return found
    }

    /// The account's other device reads `room` up to `event`: its `m.read` receipt at the server.
    func readElsewhere(_ event: EventId, in room: RoomId) async throws {
        try await elsewhere.receipt(event, in: room)
    }

    /// Settles the rig, then moves its clocks past the reconciler's coalescing, so every decided row is presented.
    func settlePresented() async throws {
        try await rig.time.settle()
        try await rig.time.advance(by: PresentationReconciler.coalescing)
    }
}

/// Messages bob sends to an account's rooms: `perRoom` into each room, message `mentions[r]` of room `r` mentioning
/// the user, each with a text no other message shares.
struct RigSends: Sendable {
    /// Event IDs by room, in sending order.
    let events: [[EventId]]
    /// Texts by room, in sending order.
    let texts: [[String]]

    /// Sends them, room after room.
    static func send(perRoom: Int, rooms: [RoomId], mentions: [Int: Int] = [:], prefix: String, in catchUp: CatchUpRig) async throws -> RigSends {
        let user = catchUp.account.user.userId.rawValue
        var events: [[EventId]] = []
        var texts: [[String]] = []
        for (roomIndex, room) in rooms.enumerated() {
            var roomEvents: [EventId] = []
            var roomTexts: [String] = []
            for index in 0..<perRoom {
                let text = BurstText.text("\(prefix) r\(roomIndex)", index)
                let content: JSONValue =
                    mentions[roomIndex] == index
                    ? ["msgtype": "m.text", "body": .string("\(user) \(text)"), "m.mentions": ["user_ids": [.string(user)]]]
                    : ["msgtype": "m.text", "body": .string(text)]
                roomEvents.append(try await catchUp.bob.send(content, type: "m.room.message", in: room))
                roomTexts.append(text)
            }
            events.append(roomEvents)
            texts.append(roomTexts)
        }
        return RigSends(events: events, texts: texts)
    }

    /// Every event, room after room.
    var all: [EventId] {
        events.flatMap { $0 }
    }
}

/// A time nobody observed the account (PN 1.3.4): the owner's machine asleep, or its network gone while it is awake,
/// with the account's `/sync`s held at the server, so nothing reaches the owner until the night ends.
///
/// `begin` turns the server's long polls into ones answered only by news (`LongPollMode.parkUntilAnswered`), has bob
/// send `flush` so the owner's current long poll is answered and the next one parks with no timer, settles, then holds
/// the account's `/sync`s (`ServerModel.holdSyncs(of:)`): the parked one stays parked whatever is written. The last
/// response before the night is the flush's. `end` moves the clocks (`asleep`: the machine sleeps, its suspending
/// clocks stand still; `awake`: an outage, every clock moves and the owner's own request deadlines run out and are
/// retried, as a blackholed network makes them), releases the `/sync`s, delivers `didWake` after a sleep, gives the
/// long polls back their timeout and settles: the owner's first response after the night carries everything since the
/// flush, and its window runs from the flush's receipt.
struct RigNight: Sendable {
    /// The account.
    let catchUp: CatchUpRig

    /// How long a night lasts by default: past the 120 s live bound, so the window of the first response after it is
    /// over the bound and its events are classified by age.
    static let length = Duration.seconds(130)

    /// Begins the night after bob's `flush` message into `room`; the owner hears `willSleep` when `asleep`.
    static func begin(_ catchUp: CatchUpRig, flush room: RoomId, rest: NightRest) async throws -> RigNight {
        catchUp.rig.server.setLongPolls(.parkUntilAnswered)
        try await catchUp.bob.send(text: "flush", in: room)
        try await catchUp.rig.time.settle()
        catchUp.rig.model.holdSyncs(of: catchUp.account.user)
        if case .asleep = rest {
            try await catchUp.owner.command("sleep")
        }
        try await catchUp.rig.time.settle()
        return RigNight(catchUp: catchUp)
    }

    /// Ends the night after `length` of `rest`: the owner receives everything since the flush.
    func end(after length: Duration = Self.length, rest: NightRest) async throws {
        let rig = catchUp.rig
        switch rest {
        case .asleep:
            try await rig.time.sleepMachine(for: length)
        case .awake:
            try await rig.time.advance(by: length)
        }
        rig.server.setLongPolls(.answerEmptyAtTimeout)
        rig.model.releaseSyncs(of: catchUp.account.user)
        if case .asleep = rest {
            try await catchUp.owner.command("wake")
        }
        try await catchUp.settlePresented()
    }
}

/// How the owner's machine spends a `RigNight`.
enum NightRest: Sendable, Equatable {
    /// Asleep: only the continuous clocks move.
    case asleep
    /// Awake: every clock moves.
    case awake
}

/// Why a rig catch-up step failed.
enum RigCatchUpFailure: Error, Equatable {
    /// The server refused the request at this path.
    case refused(String)
}
