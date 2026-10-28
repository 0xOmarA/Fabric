package import FabricCore
package import FabricPresentation
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// One account's pinned events (DC 9.12, 13.3; DESIGN 3.8.5 Pin or Unpin, 3.13 Pinned Messages; W14.6, W14.8): the read
/// of a room's pinned list, Pin and Unpin, and the fetch of the pins the store lacks.
///
/// The read is `PinnedEventsReading` on the account's UI reader pool, the store only. Pin and Unpin are shared-document
/// edits of `m.room.pinned_events` (`PinnedPatch.pin`, `.unpin`), each a `sync.editSharedDocument` command on its
/// document's lane, as the notification backends submit theirs, so the owner reads the latest list, patches it, sends
/// the `PUT` and reads it back (backbone 4.5, Law 16), keeping every entry it does not touch. An edit the room's power
/// levels refuse (DC 9.7, `PinnedEventsReading.mayEditPins`) is refused here with its reason and sends nothing; while
/// the levels are unknown the edit is recorded and the server decides. `resolve` fetches each unknown pin by ID through
/// the account's event loader and reads the list again: a pin the server refuses or does not have is then not visible
/// (`event_fetch` remembers it), and one it could not answer for now stays unknown.
///
/// ```swift
/// let pins = try await surface.pins.pins(of: room)
/// _ = await surface.pins.pin(event, in: room)          // PUT /rooms/{roomId}/state/m.room.pinned_events/
/// let resolved = await surface.pins.resolve(pins)
/// ```
nonisolated package struct AccountPins: Sendable {
    /// The account's user, whose power the edits need.
    private let user: UserId
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// Records the edits.
    private let commands: any CommandSubmitter
    /// Fetches events by ID through the account's loader.
    private let events: any EventFetching
    /// The pinned list's read, decrypting through EI's stored results.
    private let reading: PinnedEventsReading

    /// The pins of `user`'s account over its `readers`, `commands` and `events`.
    package init(user: UserId, readers: ReaderPool, commands: any CommandSubmitter, events: any EventFetching) {
        self.user = user
        self.readers = readers
        self.commands = commands
        self.events = events
        reading = PinnedEventsReading(plaintext: DecryptedRelationPlaintext())
    }

    /// `room`'s pinned list as the store holds it now.
    package func pins(of room: RoomId) async throws(StoreFailure) -> RoomPins {
        let reading = reading
        return try await readers.read { snapshot throws(StoreFailure) in try reading.pins(of: room, in: snapshot) }.value
    }

    /// Pins `event` at the end of `room`'s list.
    package func pin(_ event: EventId, in room: RoomId) async -> PinEditOutcome {
        await edit(.pin(event), in: room)
    }

    /// Unpins every copy of `event` from `room`'s list.
    package func unpin(_ event: EventId, in room: RoomId) async -> PinEditOutcome {
        await edit(.unpin(event), in: room)
    }

    /// Fetches every unknown pin of `pins` by ID, then reads the room's list again.
    package func resolve(_ pins: RoomPins) async -> PinResolution {
        for event in pins.unknown {
            _ = await events.fetch(event, in: pins.room)
        }
        do throws(StoreFailure) {
            return .read(try await self.pins(of: pins.room))
        } catch {
            Log.ui.error("a pinned list could not be read after its fetches: \(String(describing: error), privacy: .public)")
            return .unreadable
        }
    }

    /// Records `patch` of `room`'s pinned list unless the room's power levels refuse it.
    private func edit(_ patch: PinnedPatch, in room: RoomId) async -> PinEditOutcome {
        let user = user
        let verdict: CapabilityVerdict
        do throws(StoreFailure) {
            verdict = try await readers.read { snapshot throws(StoreFailure) in
                try PinnedEventsReading.mayEditPins(as: user, in: room, snapshot: snapshot)
            }.value
        } catch {
            Log.ui.error("the power to edit a pinned list could not be read: \(String(describing: error), privacy: .public)")
            return .failed(.unreadable)
        }
        if case .denied(let denial) = verdict {
            return .refused(denial)
        }
        do {
            let keyed = try KeyedDocumentEdit(.pinnedEvents(room, patch))
            _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
            return .recorded
        } catch {
            Log.ui.error("a pinned-list edit could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
    }
}

/// How a Pin or Unpin ended.
package enum PinEditOutcome: Sendable, Equatable {
    /// The edit is recorded; the owner sends it and the list follows its echo.
    case recorded
    /// The room's power levels refuse it, for this reason; nothing was sent.
    case refused(CapabilityDenial)
    /// It could not be recorded.
    case failed(PinEditFailure)
}

/// Why a Pin or Unpin could not be recorded.
package enum PinEditFailure: Sendable, Equatable {
    /// The store could not be read for the room's power.
    case unreadable
    /// The command could not be written.
    case storage
}

/// The pinned list after `AccountPins.resolve`.
package enum PinResolution: Sendable, Equatable {
    /// The list read again after the fetches.
    case read(RoomPins)
    /// The store could not be read.
    case unreadable
}
