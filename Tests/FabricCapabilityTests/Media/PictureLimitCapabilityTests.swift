import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// A picture under the automatic download limit loads by itself on a fresh account, in either kind of room (the lead's
/// decision of 2026-11-17: one limit, 5 MB by default, for every original fetched without asking; row C7 saw a 2 MB
/// encrypted picture with no thumbnail wait for Load). Alice's app is composed from its composition root with nothing of
/// Settings ever written, and Bob, a nio client, sends a 2 MB picture with no thumbnail; Alice's row must draw it, never
/// offer Load. In the unencrypted room the server's thumbnail is answered 404, so the original is the only source there
/// too.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PictureLimitCapabilityTests {
    /// The kind of room.
    enum RoomKind: String, CaseIterable, Sendable, CustomStringConvertible {
        /// Plain media.
        case unencrypted
        /// Encrypted attachments.
        case encrypted

        /// The name in results.
        var description: String { rawValue }
    }

    /// A 2 MB picture with no thumbnail is drawn in its row on a fresh account, with the original fetched once.
    @Test(arguments: RoomKind.allCases)
    func aTwoMegabytePictureLoadsByItselfOnAFreshAccount(room kind: RoomKind) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.mediaExtensions + CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Pictures", encryption: kind == .encrypted ? .encrypted : .plain, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            if kind == .encrypted {
                try await app.settleKeys(of: alice, knownTo: bob)
            }
            try await app.open(room)
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "/media/thumbnail/"),
                .replace(ReplacementResponse(status: 404, body: .json(["errcode": "M_NOT_FOUND", "error": "no thumbnail"])), forward: .never))
            let picture = Self.noisePNG(width: 820, height: 820)
            let file = try MediaCapabilityTests.write(picture, named: "harbour.png")
            let limit = try app.window.downloadLimit.bytes

            // Act
            let sent: EventId
            switch kind {
            case .unencrypted:
                let url = try await bob.uploadMedia(at: file, contentType: "image/png")
                sent = try await bob.sendMedia(
                    CapabilityMediaMessage(
                        messageType: "m.image", name: "harbour.png", url: url, mimeType: "image/png", size: Int64(picture.count), width: 820,
                        height: 820),
                    to: room)
            case .encrypted:
                let attachment = try await bob.uploadEncryptedMedia(at: file)
                sent = try await bob.sendMedia(
                    CapabilityMediaMessage(messageType: "m.image", name: "harbour.png", file: attachment, mimeType: "image/png", size: Int64(picture.count)),
                    to: room)
            }
            try await app.settle("Bob's picture drawn, or offering Load, in Alice's row") {
                switch Self.tile(of: sent, in: app) {
                case .picture?, .animation?, .needsLoad?, .failed?: true
                case .preview?, .placeholder?, nil: false
                }
            }

            // Assert
            let shown = Self.tile(of: sent, in: app)
            let downloads = try await app.listener.finishedLog { $0.method == "GET" && $0.path.contains("/media/download/") }
            #expect(limit == 5 << 20, "a fresh account's limit is \(limit) bytes")
            #expect(picture.count > 1 << 20 && picture.count < 5 << 20, "the picture is \(picture.count) bytes")
            guard case .picture = shown else {
                Issue.record("the row shows \(String(describing: shown)) for a \(picture.count)-byte picture under a \(limit)-byte limit")
                return
            }
            #expect(downloads.filter { $0.status == 200 }.count == 1)
        }
    }

    /// Row C7's encrypted picture, as the row sends it: a nio device its owner never cross-signed, a 1000 × 750 PNG of
    /// about 2 MB uploaded as nio encrypts a file (its `file` object, no `thumbnail_file`), sent as soon as the room's
    /// key reached Alice's device. The row draws the picture, and every label its row carries on the way is recorded.
    @Test func anEncryptedPictureFromADeviceNobodyCrossSignedDrawsAndItsLabelsAreRecorded() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Sealed pictures", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let picture = Self.noisePNG(width: 1000, height: 750)
            let file = try MediaCapabilityTests.write(picture, named: "sealed.png")
            var labels: [String] = []

            // Act
            let attachment = try await bob.uploadEncryptedMedia(at: file)
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(messageType: "m.image", name: "sealed.png", file: attachment, mimeType: "image/png", size: Int64(picture.count)),
                to: room)
            try await app.settle("Bob's picture drawn, offering Load or failing in Alice's row") {
                if let label = Self.label(of: sent, in: app), labels.last != label {
                    labels.append(label)
                }
                switch Self.tile(of: sent, in: app) {
                case .picture?, .animation?, .needsLoad?, .failed?: return true
                case .preview?, .placeholder?, nil: return false
                }
            }
            if let label = Self.label(of: sent, in: app), labels.last != label {
                labels.append(label)
            }

            // Assert
            print("C7 LABELS: \(labels)")
            guard case .picture = Self.tile(of: sent, in: app) else {
                Issue.record("the row shows \(String(describing: Self.tile(of: sent, in: app))); its labels were \(labels)")
                return
            }
            #expect(labels.last?.contains(", Photo") == true, "the drawn row is read as \(labels.last ?? "nothing")")
        }
    }

    /// The accessibility label of `event`'s row, when the row is on the table.
    static func label(of event: EventId, in app: CapabilityApp) -> String? {
        guard let timeline = try? app.window.timeline,
            let index = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed),
            let row = timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
        else {
            return nil
        }
        return row.accessibilityLabel()
    }

    /// What the media box of `event`'s row shows, when the row is on the table.
    static func tile(of event: EventId, in app: CapabilityApp) -> MediaTileShown? {
        guard let timeline = try? app.window.timeline,
            let index = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed),
            let row = timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
        else {
            return nil
        }
        return row.mediaBox.shown
    }

    /// A PNG of `width` × `height` pixels of seeded noise, which does not compress: about three bytes a pixel.
    static func noisePNG(width: Int, height: Int) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        func little(_ value: Int) -> [UInt8] {
            let word = UInt32(truncatingIfNeeded: value)
            return [UInt8(word & 0xFF), UInt8(word >> 8 & 0xFF), UInt8(word >> 16 & 0xFF), UInt8(word >> 24)]
        }
        var bytes: [UInt8] =
            Array("BM".utf8) + little(54 + rowBytes * height) + little(0) + little(54) + little(40) + little(width) + little(height)
            + [1, 0, 24, 0] + little(0) + little(rowBytes * height) + little(2_835) + little(2_835) + little(0) + little(0)
        var state: UInt32 = 12_345
        for _ in 0..<height {
            var row = [UInt8](repeating: 0, count: rowBytes)
            for index in 0..<(width * 3) {
                state = state &* 1_664_525 &+ 1_013_904_223
                row[index] = UInt8(truncatingIfNeeded: state >> 24)
            }
            bytes += row
        }
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return Data()
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
