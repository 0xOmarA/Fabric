import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Removing a guest (EI 1.11, 1.36; ES 1.4.7): the local wipe, and leaves instead of `/logout`, through the production
/// `GuestRemoval` of the `ProcessRuntime` that owns the guest (`GuestChat` of `GuestWorld`: a `ServerModel` on one manual
/// clock nothing advances). Every read follows an idle settle (`GuestWorld.settle()`), by which the removal's journal has
/// run to its end, its wipe included; Bob's view of the guest's membership is the model's state.
@Suite(.serialized, .scratchDirectory)
struct GuestRemovalTests {
    /// With "Leave conversations" on (offered for an active guest), the removal leaves both rooms the guest joined and
    /// declines the one it is invited to: one `POST /rooms/{roomId}/leave` per room and no `/logout`; Bob reads the guest's
    /// membership as `leave` in each, the registry row is gone and the account's directory with it.
    @Test func removingAGuestThatLeavesItsConversationsLeavesEveryRoomOnceAndSendsNoLogout() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [.plain, .plain])
        let world = chat.world
        let invited = try await chat.bob.createRoom(inviting: [world.guest.userId], encrypted: false)
        await world.settle()
        let rooms = chat.rooms + [invited]
        let removal = chat.launch.runtime.guestRemoval()
        let start = world.server.exchanges.count

        // Act
        let offered = await removal.confirmation(of: world.key)
        let removed = await removal.remove(world.key, consent: DestructiveConsent(confirming: .account(world.key)), leaveConversations: true)
        await world.settle()
        let requests = world.guestRequests(from: start)
        let row = try await GuestRemovalSteps.row(of: world)
        let directory = GuestRemovalSteps.directoryExists(of: world)
        let memberships = rooms.map { world.model.membership(of: world.guest.userId, in: $0) }
        await chat.end()

        // Assert
        #expect(offered == .guest(leaveConversations: .offered))
        #expect(GuestRemovalSteps.started(removed))
        #expect(requests.filter(GuestRemovalSteps.isLeave).map(\.path).sorted() == rooms.map(GuestRemovalSteps.leavePath).sorted())
        #expect(requests.filter(GuestRemovalSteps.isLogout).map(\.path) == [])
        #expect(memberships == ["leave", "leave", "leave"])
        #expect(row == nil)
        #expect(!directory)
    }

    /// "Leave conversations" is asked for, and the guest's rooms cannot be read at that moment (the guest store answers
    /// `busy`; audit once-and-order-4, B-9): the removal does not start, so it never removes a guest that stays a member of
    /// every room; it says so, the row and the directory stay, and nothing reaches the server. Tried again once the read
    /// answers, it leaves the room and removes the guest.
    @Test func aGuestWhoseRoomsCannotBeReadIsNotRemovedAndCanBeTriedAgain() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [.plain])
        let world = chat.world
        let store = GuestRoomReads.store(of: chat.launch.runtime.environment)
        let refusing = Mutex(true)
        let reads = GuestRoomReads { guest throws(StoreFailure) in
            if refusing.withLock({ $0 }) {
                throw .busy
            }
            return try await store.rooms(of: guest)
        }
        let removal = chat.launch.runtime.guestRemoval(roomReads: reads)
        let consent = DestructiveConsent(confirming: .account(world.key))
        let start = world.server.exchanges.count

        // Act
        let refused = await removal.remove(world.key, consent: consent, leaveConversations: true)
        await world.settle()
        let requestsWhileRefused = world.guestRequests(from: start)
        let rowWhileRefused = try await GuestRemovalSteps.row(of: world)
        let directoryWhileRefused = GuestRemovalSteps.directoryExists(of: world)
        refusing.withLock { $0 = false }
        let removed = await removal.remove(world.key, consent: consent, leaveConversations: true)
        await world.settle()
        let requests = world.guestRequests(from: start)
        let membership = world.model.membership(of: world.guest.userId, in: chat.rooms[0])
        let row = try await GuestRemovalSteps.row(of: world)
        await chat.end()

        // Assert
        #expect(refused == .conversationsUnreadable(.busy))
        #expect(requestsWhileRefused.map(\.path) == [])
        #expect(rowWhileRefused?.stage == .active)
        #expect(directoryWhileRefused)
        #expect(GuestRemovalSteps.started(removed))
        #expect(requests.filter(GuestRemovalSteps.isLeave).map(\.path) == [GuestRemovalSteps.leavePath(chat.rooms[0])])
        #expect(membership == "leave")
        #expect(row == nil)
    }

    /// With "Leave conversations" off, the removal sends nothing at all from the guest's device: it stays joined in Bob's
    /// room, while the registry row and the account's directory are gone.
    @Test func removingAGuestThatKeepsItsConversationsSendsNoRequest() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [.plain])
        let world = chat.world
        let removal = chat.launch.runtime.guestRemoval()
        let start = world.server.exchanges.count

        // Act
        let removed = await removal.remove(world.key, consent: DestructiveConsent(confirming: .account(world.key)), leaveConversations: false)
        await world.settle()
        let requests = world.guestRequests(from: start)
        let row = try await GuestRemovalSteps.row(of: world)
        let directory = GuestRemovalSteps.directoryExists(of: world)
        let membership = world.model.membership(of: world.guest.userId, in: chat.rooms[0])
        await chat.end()

        // Assert
        #expect(GuestRemovalSteps.started(removed))
        #expect(requests.map(\.path) == [])
        #expect(membership == "join")
        #expect(row == nil)
        #expect(!directory)
    }

    /// The server answers the guest's leave `401 M_UNKNOWN_TOKEN` (its token is gone): the leave step ends there, one
    /// leave was sent and no `/logout`, and the removal still completes, the row and the directory gone.
    @Test func aRefusedLeaveEndsTheLeaveStepAndTheRemovalStillCompletes() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [.plain])
        let world = chat.world
        world.server.enqueue(
            .response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "Unknown token")),
            for: RequestPattern(.post, GuestRemovalSteps.leavePath(chat.rooms[0])))
        let removal = chat.launch.runtime.guestRemoval()
        let start = world.server.exchanges.count

        // Act
        let removed = await removal.remove(world.key, consent: DestructiveConsent(confirming: .account(world.key)), leaveConversations: true)
        await world.settle()
        let requests = world.guestRequests(from: start)
        let row = try await GuestRemovalSteps.row(of: world)
        let directory = GuestRemovalSteps.directoryExists(of: world)
        await chat.end()

        // Assert
        #expect(GuestRemovalSteps.started(removed))
        #expect(requests.filter(GuestRemovalSteps.isLeave).map(\.path) == [GuestRemovalSteps.leavePath(chat.rooms[0])])
        #expect(requests.filter(GuestRemovalSteps.isLogout).map(\.path) == [])
        #expect(row == nil)
        #expect(!directory)
    }

    /// A guest whose session the server ended (`softLoggedOut`) is offered removal only, without "Leave conversations",
    /// while an active guest is offered the checkbox on by default.
    @Test func aGuestTheServerSignedOutIsOfferedRemovalWithoutLeavingItsConversations() async throws {
        // Arrange
        let chat = try await GuestChat.start(role: .app, rooms: [])
        let world = chat.world
        let removal = chat.launch.runtime.guestRemoval()
        let active = await removal.confirmation(of: world.key)
        let row = try #require(try await GuestRemovalSteps.row(of: world))

        // Act
        _ = try await world.unit.registry.transition(world.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        await world.settle()
        let ended = await removal.confirmation(of: world.key)
        await chat.end()

        // Assert
        #expect(active == .guest(leaveConversations: .offered))
        #expect(ended == .endedGuest)
    }
}

/// The reads and request classes of the removal tests.
enum GuestRemovalSteps {
    /// The path of a leave of `room`, as on the wire.
    static func leavePath(_ room: RoomId) -> String {
        "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/leave"
    }

    /// Whether `request` leaves a room.
    static func isLeave(_ request: ServerRequest) -> Bool {
        request.method == .post && request.path.hasSuffix("/leave")
    }

    /// Whether `request` signs a device out.
    static func isLogout(_ request: ServerRequest) -> Bool {
        request.path.hasPrefix("/_matrix/client/v3/logout")
    }

    /// The guest's registry row, nil once it is gone.
    static func row(of world: GuestWorld) async throws -> RegisteredAccount? {
        try await world.unit.registry.accounts().first { $0.key == world.key }
    }

    /// Whether the guest's account directory exists.
    static func directoryExists(of world: GuestWorld) -> Bool {
        FileManager.default.fileExists(atPath: StoreLocation(root: world.unit.paths, account: world.key).paths.directory.path(percentEncoded: false))
    }

    /// Whether a removal entered the journal.
    static func started(_ outcome: GuestRemovalOutcome) -> Bool {
        if case .removalStarted = outcome {
            return true
        }
        return false
    }
}
