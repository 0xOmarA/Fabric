import AppKit
import FabricCore
import FabricJSON
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A synthetic encrypted MOV on the timeline and the media requests its tile starts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VideoTileTests {
    /// What a sender included with the video.
    enum VideoCase: CaseIterable {
        case thumbnail, noThumbnail, corruptThumbnail, large
    }

    /// The tile keeps its play glyph and duration, uses the sender's thumbnail when it can, and skips oversized posters.
    /// When the thumbnail is absent or corrupt, the tile draws a poster with the MOV's rotation and clears the scratch files.
    @Test(arguments: VideoCase.allCases)
    func theVideoAlwaysShowsPlayAndUsesTheBestAvailablePicture(_ fixture: VideoCase) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "video-tile")
        let event = "$video:example.org"
        let room = try RoomId("!videos:example.org")
        let peer = try UserId("@sender:example.org")
        let posterSource = TimelineMediaInterest(source: await rig.timelineSource())
        let (message, requests) = try Self.video(fixture, in: rig)
        let store = try await ListsStore.make(named: "video-transcript")
        try await store.join(room, name: "Videos", members: [peer])
        try await store.sync([ListsMessage(event, in: room, from: peer, type: "m.room.message", content: message, at: 1_700_000_100_000)])
        let window = TimelineWindow(store: store, time: rig.time, media: posterSource)

        // Act
        _ = await window.show(room)
        await rig.time.settle()
        let row = try #require(PictureTileTests.row(event, in: window))
        row.layoutSubtreeIfNeeded()
        let box = row.mediaBox

        // Assert
        #expect(rig.transfers.requests == requests)
        #expect(box.showsPlay)
        #expect(box.videoDurationText == "0:01")
        switch fixture {
        case .large:
            #expect(!box.showsImage)
            let size = ByteCountFormatter.string(fromByteCount: Self.largeBytes, countStyle: .file)
            #expect(box.videoSizeText == size)
        case .thumbnail:
            let image = try #require(posterSource.image(for: .item(.event(try EventId(event)))))
            #expect(box.showsImage)
            #expect(image.width == image.height, "the sender's square thumbnail is distinct from the portrait poster")
        case .noThumbnail, .corruptThumbnail:
            let image = try #require(posterSource.image(for: .item(.event(try EventId(event)))))
            #expect(box.showsImage)
            #expect(image.width * 3 == image.height * 2, "the local poster applies the MOV's portrait rotation")
            let scratch = rig.root.appending(path: "tmp/Fabric/1", directoryHint: .isDirectory)
            #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path(percentEncoded: false)).isEmpty)
        }

        window.close()
        await store.release()
        try await rig.end()
    }

    /// Just over the poster download ceiling.
    private static let largeBytes: Int64 = 25_000_001

    /// The content of an m.video after event decryption, and the encrypted resources the server serves.
    private static func video(_ fixture: VideoCase, in rig: ImageLoadingRig) throws -> (String, [String]) {
        let original = try ImageLoadingRig.encrypted(try #require(Data(base64Encoded: movie, options: .ignoreUnknownCharacters)), at: ImageLoadingRig.uri("original"))
        let originalPath = ImageLoadingRig.downloadPath("original")
        rig.transfers.answer(originalPath, .bytes(original.ciphertext))
        var info = MediaInfo(
            size: try ImageLoadingRig.size(32, 48),
            byteCount: .valid(try ByteCount(fixture == .large ? largeBytes : Int64(original.ciphertext.count))),
            mimeType: .hint(try MIMEType("video/quicktime")), duration: .valid(try MediaDuration(milliseconds: 1_000)))
        var requests: [String] = []
        if fixture == .thumbnail || fixture == .corruptThumbnail {
            let pixels = fixture == .thumbnail ? ImageLoadingRig.png(width: 64, height: 64) : Data("not an image".utf8)
            let thumbnail = try ImageLoadingRig.encrypted(pixels, at: ImageLoadingRig.uri("thumbnail"))
            info.thumbnailFile = thumbnail.file
            let path = ImageLoadingRig.downloadPath("thumbnail")
            rig.transfers.answer(path, .bytes(thumbnail.ciphertext))
            requests.append(path)
        }
        if fixture == .noThumbnail || fixture == .corruptThumbnail {
            requests.append(originalPath)
        }
        let message = MediaMessage(file: original.file, filename: "clip.mov", info: info)
        var content = ContentWriter()
        content.write("msgtype", "m.video")
        content.write("body", "clip.mov")
        message.write(into: &content)
        return (String(decoding: try CanonicalJSON.encode(content.finish(extensions: JSONObject())), as: UTF8.self), requests)
    }

    /// One red 48 × 32 H.264 frame in a MOV with a 90-degree display transform.
    private static let movie = """
    AAAAFGZ0eXBxdCAgAAACAHF0ICAAAAAId2lkZQAAAtttZGF0AAACrQYF//+p3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2
    NSByMzIyMiBiMzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyNSAtIGh0dHA6Ly93d3cu
    dmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTEgcmVmPTMgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4Mzow
    eDExMyBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3JhbmdlPTE2IGNocm9tYV9t
    ZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0t
    MiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2Vk
    PTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0zIGJfcHlyYW1pZD0yIGJfYWRhcHQ9MSBiX2Jp
    YXM9MCBkaXJlY3Q9MSB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWlnaHRwPTIga2V5aW50PTI1MCBrZXlpbnRfbWluPTEgc2NlbmVj
    dXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00MCByYz1jcmYgbWJ0cmVlPTEgY3JmPTIzLjAgcWNvbXA9MC42MCBx
    cG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjAwAIAAAAAeZYiEABX//uzPfgU2aOYvw/FFc458
    deOY03yjKJ+nAAACzG1vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAAQAAAAEAAAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAA
    AAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAJYdHJhawAAAFx0a2hkAAAAAwAAAAAA
    AAAAAAAAAQAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAD//wAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAwAAAAIAAA
    AAAAJGVkdHMAAAAcZWxzdAAAAAAAAAABAABAAAAAAAAAAQAAAAAB0G1kaWEAAAAgbWRoZAAAAAAAAAAAAAAAAAAAQAAAAEAAf/8A
    AAAAAC1oZGxyAAAAAG1obHJ2aWRlAAAAAAAAAAAAAAAADFZpZGVvSGFuZGxlcgAAAXttaW5mAAAAFHZtaGQAAAABAAAAAAAAAAAA
    AAAsaGRscgAAAABkaGxydXJsIAAAAAAAAAAAAAAAAAtEYXRhSGFuZGxlcgAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwg
    AAAAAQAAAQ9zdGJsAAAAq3N0c2QAAAAAAAAAAQAAAJthdmMxAAAAAAAAAAEAAAAARkZNUAAAAgAAAAIAADAAIABIAAAASAAAAAAA
    AAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAANWF2Y0MBZAAK/+EAGGdkAAqs2U1sBEAAAAMAQAAAAwCD
    xIllgAEABmjr48siwP34+AAAAAAQcGFzcAAAAAEAAAABAAAAGHN0dHMAAAAAAAAAAQAAAAEAAEAAAAAAHHN0c2MAAAAAAAAAAQAA
    AAEAAAABAAAAAQAAABRzdHN6AAAAAAAAAtMAAAABAAAAFHN0Y28AAAAAAAAAAQAAACQ=
    """
}
