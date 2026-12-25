package import FabricCore
package import FabricPresentation
package import FabricProtocol
package import FabricRuntime
internal import FabricStrings
internal import Foundation
package import FabricSync
internal import FabricWork
internal import os

/// Sends a sticker from an image pack (`stickers.md`, `image_packs.md` "Sending stickers"; R083) through the account's
/// send path, placed as the composer's text would be: the sticker is an `m.sticker` event of kind `sticker` built only by
/// `SendRoomEventCommand.sticker`, so it never takes the text path, and it carries the thread or the reply the composer
/// was writing (CR-W14-22 (2)). An account the server does not offer stickers (a guest before v1.2, ES 1.4.7) sends
/// nothing.
///
/// ```swift
/// let outcome = await StickerSends(sends: surface.sends, fallback: StoredThreadFallback(readers: surface.readers), capabilities: capabilities)
///     .send(image, in: room, placement: composer.model.placement)
/// ```
package struct StickerSends {
    /// The account's send path.
    private let sends: SendSubmitter
    /// Reads a thread's latest message for a sticker sent into the thread.
    private let fallback: any ThreadFallbackReading
    /// What the account may do.
    private let capabilities: LiveCapabilities

    /// Sends through `sends` for an account of `capabilities`, reading thread fallbacks with `fallback`.
    package init(sends: SendSubmitter, fallback: any ThreadFallbackReading, capabilities: LiveCapabilities) {
        self.sends = sends
        self.fallback = fallback
        self.capabilities = capabilities
    }

    /// Sends `image` as a sticker of `room` placed as `placement` says.
    package func send(_ image: ImagePackImage, in room: RoomId, placement: MessagePlacement, transaction: TransactionId = .generate()) async -> PlacedSendOutcome {
        guard capabilities.offers(.sticker) else {
            return .needsFullAccount(.sticker)
        }
        let relation = placement.relation(fallback: await PlacedSendRelation.fallback(of: placement, in: room, reading: fallback))
        do throws(CommandSubmitFailure) {
            let command = try SendRoomEventCommand.sticker(room: room, image: image, relation: relation, transaction: transaction)
            _ = try await sends.submit(command, origin: .ui)
            return .sent
        } catch {
            Log.ui.error("a sticker could not be recorded: \(cases: error)")
            return .notRecorded(StoreUnavailability(error))
        }
    }
}

/// Sends a one-off location (`m.room.message$m.location.yaml`; DESIGN 4.4 "Add menu > Location"; R084): one fix from the
/// injected `LocationSource`, written as an RFC 5870 `geo:` URI with its accuracy as `u=`, and a `body` that names it a
/// location with its coordinates, so a client that cannot show locations still shows where. It is placed as the
/// composer's text would be. A refused permission or a fix that does not come sends nothing and says why.
///
/// ```swift
/// let outcome = await LocationSends(sends: surface.sends, source: surface.location, fallback: fallback, capabilities: capabilities)
///     .send(in: room, placement: composer.model.placement)
/// ```
package struct LocationSends {
    /// The account's send path.
    private let sends: SendSubmitter
    /// Where the position is read.
    private let source: any LocationSource
    /// Reads a thread's latest message for a location sent into the thread.
    private let fallback: any ThreadFallbackReading
    /// What the account may do.
    private let capabilities: LiveCapabilities

    /// Sends through `sends` the positions of `source` for an account of `capabilities`, reading thread fallbacks with
    /// `fallback`.
    package init(sends: SendSubmitter, source: any LocationSource, fallback: any ThreadFallbackReading, capabilities: LiveCapabilities) {
        self.sends = sends
        self.source = source
        self.fallback = fallback
        self.capabilities = capabilities
    }

    /// Reads one fix and sends it as a location of `room` placed as `placement` says, with the coordinates as its body.
    package func send(in room: RoomId, placement: MessagePlacement) async -> PlacedSendOutcome {
        switch await fix() {
        case .fix(let fix): await send(fix, description: "", in: room, placement: placement)
        case .needsFullAccount(let action): .needsFullAccount(action)
        case .refused(let authorization): .locationRefused(authorization)
        case .failed(let failure): .locationFailed(failure)
        }
    }

    /// One fix to show the user before anything is sent (the Location sheet): asking the system for permission the
    /// first time; nothing for an account not offered locations.
    package func fix() async -> LocationReading {
        guard capabilities.offers(.location) else {
            return .needsFullAccount(.location)
        }
        switch await source.oneFix() {
        case .fix(let fix): return .fix(fix)
        case .refused(let authorization): return .refused(authorization)
        case .failed(let failure): return .failed(failure)
        }
    }

    /// Sends `fix` as a location of `room` placed as `placement` says: its `body` is `description` when the user wrote
    /// one (the spec's description of the place), else the word for a location with the coordinates, so a client that
    /// shows no locations still shows where.
    package func send(_ fix: LocationFix, description: String, in room: RoomId, placement: MessagePlacement) async -> PlacedSendOutcome {
        guard capabilities.offers(.location) else {
            return .needsFullAccount(.location)
        }
        let geo: GeoURI
        do throws(GeoURIError) {
            geo = try Self.geo(of: fix)
        } catch {
            Log.ui.error("a location fix is out of range for a geo URI: \(cases: error)")
            return .locationFailed(.unavailable)
        }
        let relation = placement.relation(fallback: await PlacedSendRelation.fallback(of: placement, in: room, reading: fallback))
        do throws(CommandSubmitFailure) {
            let written = description.trimmingCharacters(in: .whitespacesAndNewlines)
            let send = try SendRoomEventCommand.location(room: room, geo: geo, body: written.isEmpty ? Self.body(of: geo) : written, relation: relation)
            _ = try await sends.submit(send, origin: .ui)
            return .sent
        } catch {
            Log.ui.error("a location could not be recorded: \(cases: error)")
            return .notRecorded(StoreUnavailability(error))
        }
    }

    /// The `geo:` URI of `fix`: its accuracy as `u=`, its altitude when it has one.
    static func geo(of fix: LocationFix) throws(GeoURIError) -> GeoURI {
        let altitude: GeoAltitude =
            switch fix.altitude {
            case .unknown: .unstated
            case .meters(let meters): .meters(meters)
            }
        return try GeoURI(latitude: fix.latitude, longitude: fix.longitude, altitude: altitude, uncertainty: .meters(fix.accuracy))
    }

    /// The `body` of a location at `geo`: the localised word for a location and the coordinates, as `Location (51.5,
    /// -0.12)`.
    static func body(of geo: GeoURI) -> String {
        "\(L10n.previewLocation()) (\(geo.coordinates.replacingOccurrences(of: ",", with: ", ")))"
    }
}

/// What reading one fix for the Location sheet gave.
package enum LocationReading: Sendable, Equatable {
    /// The position, to show before sending.
    case fix(LocationFix)
    /// The account is not offered location messages (ES 1.4.7).
    case needsFullAccount(AccountAction)
    /// The user has not allowed location.
    case refused(LocationAuthorization)
    /// Location is allowed but no fix came.
    case failed(LocationFailure)
}

/// How a sticker or location send ended.
package enum PlacedSendOutcome: Sendable, Equatable {
    /// The send command is in the inbox; the echo shows.
    case sent
    /// The account is not offered this kind of message (ES 1.4.7).
    case needsFullAccount(AccountAction)
    /// The user has not allowed location.
    case locationRefused(LocationAuthorization)
    /// Location is allowed but no fix came.
    case locationFailed(LocationFailure)
    /// The command could not be recorded.
    case notRecorded(StoreUnavailability)
}

/// The fallback target of a placed send.
enum PlacedSendRelation {
    /// The latest event of the thread `placement` falls back to, read with `fallback`, or the root when it has none.
    static func fallback(of placement: MessagePlacement, in room: RoomId, reading fallback: any ThreadFallbackReading) async -> ThreadFallbackTarget {
        guard let root = placement.fallbackThread else {
            return .root
        }
        return await fallback.target(inThreadOf: root, in: room)
    }
}
