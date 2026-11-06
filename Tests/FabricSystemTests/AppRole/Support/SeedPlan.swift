import CoreImage
import FabricAPI
import FabricCore
import FabricJSON
import FabricMedia
import FabricProtocol
import FabricSync
import FabricTestScratch
import Foundation
import ImageIO

/// What a seeded root of the `app.*` scenarios holds (ES 1.10): the rooms of one account, the messages of each, the
/// larger rooms first, and the members of the first room. Rooms are listed in index order (room 0 has the newest
/// messages), so a scenario's "first room" is room 0.
struct SeedPlan: Sendable {
    /// The rooms.
    let rooms: Int
    /// Messages in each room that is not large.
    let messagesPerRoom: Int
    /// How many of the first rooms are large.
    let largeRooms: Int
    /// Messages in each large room.
    let largeRoomMessages: Int
    /// Joined members of room 0 besides the account's user.
    let membersInFirstRoom: Int
    /// Photos, and as many voice messages, in room 0 instead of its text messages (ES-B14), with the photos' thumbnails
    /// in the account's media cache.
    let photosAndVoicesInFirstRoom: Int

    /// A plan of `rooms` rooms, `messagesPerRoom` messages each, the first `largeRooms` with `largeRoomMessages`,
    /// `membersInFirstRoom` members in room 0, and `photosAndVoicesInFirstRoom` photos and voice messages in room 0.
    init(
        rooms: Int, messagesPerRoom: Int = 0, largeRooms: Int = 0, largeRoomMessages: Int = 0, membersInFirstRoom: Int = 0,
        photosAndVoicesInFirstRoom: Int = 0
    ) {
        self.rooms = rooms
        self.messagesPerRoom = messagesPerRoom
        self.largeRooms = largeRooms
        self.largeRoomMessages = largeRoomMessages
        self.membersInFirstRoom = membersInFirstRoom
        self.photosAndVoicesInFirstRoom = photosAndVoicesInFirstRoom
    }
}

/// The mixed messages of the seeded rooms (ES-B4 "mixed messages"): short and long plain text, formatted HTML with a
/// link and a code block, an emote and a notice, from another member, in turn.
enum MixedMessage {
    /// The sender of every seeded message.
    static let sender = "@other:fabric.test"

    /// The message of `index` in `room` at `timestamp`, as a sync batch carries it.
    static func event(_ index: Int, in room: RoomId, at timestamp: Int64) throws -> BatchEvent {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let content: String =
            switch index % 5 {
            case 0: #"{"msgtype":"m.text","body":"Message \#(index)"}"#
            case 1:
                #"{"msgtype":"m.text","body":"Message \#(index): a longer paragraph that wraps over several lines of the timeline, so the measured heights differ from row to row and the layout has real work to do as the rows come into view."}"#
            case 2:
                #"{"msgtype":"m.text","body":"Formatted \#(index)","format":"org.matrix.custom.html","formatted_body":"<p><b>Formatted</b> \#(index) with a <a href=\"https://example.org\">link</a></p><pre><code>let value = \#(index)</code></pre>"}"#
            case 3: #"{"msgtype":"m.emote","body":"waves \#(index)"}"#
            default: #"{"msgtype":"m.notice","body":"Notice \#(index)"}"#
            }
        let json = #"{"event_id":"$\#(local)-m\#(index)","type":"m.room.message","sender":"\#(sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
        guard case .valid(let event, let raw) = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) else {
            throw AgentRigError.tool("a seeded message did not decode")
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// The media room of ES-B14: 12 MP photos and voice messages from another member, in turn, the photos served from the
/// account's media cache (the bench root is offline), so the timeline decodes their thumbnails as it scrolls.
enum MediaMessage {
    /// The message of `index` in `room` at `timestamp`: a photo at even indexes, a voice message at odd ones.
    static func event(_ index: Int, in room: RoomId, at timestamp: Int64) throws -> BatchEvent {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let content: String =
            index % 2 == 0
            ? #"{"msgtype":"m.image","body":"photo\#(index).jpg","url":"\#(photoURI(index))","info":{"mimetype":"image/jpeg","w":4000,"h":3000,"size":3500000}}"#
            : #"{"msgtype":"m.audio","body":"voice\#(index).ogg","url":"mxc://fabric.test/voice\#(index)","info":{"mimetype":"audio/ogg","duration":4000,"size":20000},"org.matrix.msc3245.voice":{},"org.matrix.msc1767.audio":{"duration":4000,"waveform":[0,256,512,768,1024,512,256,0]}}"#
        let json = #"{"event_id":"$\#(local)-media\#(index)","type":"m.room.message","sender":"\#(MixedMessage.sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
        guard case .valid(let event, let raw) = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) else {
            throw AgentRigError.tool("a seeded media message did not decode")
        }
        return BatchEvent(event, raw: raw.bytes)
    }

    /// The content URI of the photo of `index`.
    static func photoURI(_ index: Int) -> String {
        "mxc://fabric.test/photo\(index)"
    }

    /// Puts the server thumbnails of the photos among the first `count` media messages into the media cache at
    /// `directory`, in every bucket a timeline row may ask for (its scale decides between them), as the repository would
    /// have cached them from the server.
    static func cacheThumbnails(of count: Int, in directory: URL) async throws {
        // The account's cache directory, which the owner makes at acquisition; the cache makes only `media/` in it.
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cache = DiskMediaCache(directory: directory)
        let jpeg = try thumbnailJPEG()
        let staging = try TestScratch.newFolder(named: "thumbnails")
        for index in stride(from: 0, to: count, by: 2) {
            let uri = try MxcUri(photoURI(index))
            for bucket in [ThumbnailBucket.scale320x240, .scale640x480, .scale800x600] {
                let key = try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(bucket, .still))
                let file = staging.appending(path: "\(index)-\(bucket)", directoryHint: .notDirectory)
                try jpeg.write(to: file)
                _ = try await cache.importFile(file, as: key.digest, pool: .thumbnails, content: .plainBytes)
            }
        }
    }

    /// A 640 × 480 JPEG of a plain colour, the size of a server thumbnail of a 12 MP photo.
    private static func thumbnailJPEG() throws -> Data {
        let image = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480))
        guard let rendered = CIContext().createCGImage(image, from: image.extent) else {
            throw AgentRigError.tool("the thumbnail could not be drawn")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            throw AgentRigError.tool("the thumbnail could not be encoded")
        }
        CGImageDestinationAddImage(destination, rendered, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw AgentRigError.tool("the thumbnail could not be encoded")
        }
        return data as Data
    }
}
