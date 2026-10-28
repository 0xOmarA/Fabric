package import Foundation

/// Frames over a byte stream (the test host's loopback relay, agent access 3.10): a 4-byte big-endian length, then
/// the frame as a binary property list. The XPC transport needs none of this, since the Swift XPC API encodes
/// `Codable` itself.
package enum FrameCodec {
    /// The largest encoded frame accepted: a 256 KiB chunk with its envelope, with room to spare.
    package static let maximumFrameBytes = 1024 * 1024

    /// The length-prefixed bytes of one frame.
    package static func encode<Frame: Encodable>(_ frame: Frame) throws(FrameCodecFault) -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body: Data
        do {
            body = try encoder.encode(frame)
        } catch {
            throw .unencodable
        }
        guard body.count <= maximumFrameBytes else {
            throw .tooLarge(body.count)
        }
        let length = UInt32(body.count)
        var bytes = Data([UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        bytes.append(body)
        return bytes
    }
}

/// Collects bytes from a stream and cuts them into frame bodies, whatever their type.
package struct FrameBodies: Sendable {
    /// Bytes received and not yet cut.
    private var buffer = Data()

    /// An empty cutter.
    package init() {}

    /// Adds received bytes and answers every body they complete, in order.
    package mutating func consume(_ bytes: Data) throws(FrameCodecFault) -> [Data] {
        buffer.append(bytes)
        var bodies: [Data] = []
        while buffer.count >= 4 {
            let start = buffer.startIndex
            let length = Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16 | Int(buffer[start + 2]) << 8
                | Int(buffer[start + 3])
            guard length <= FrameCodec.maximumFrameBytes else {
                throw .tooLarge(length)
            }
            guard buffer.count >= 4 + length else {
                break
            }
            bodies.append(Data(buffer[(start + 4)..<(start + 4 + length)]))
            buffer = Data(buffer[(start + 4 + length)...])
        }
        return bodies
    }
}

/// Collects bytes from a stream and cuts them into frames of one type.
package struct FrameReader<Frame: Decodable>: Sendable {
    /// The body cutter.
    private var bodies = FrameBodies()

    /// An empty reader.
    package init() {}

    /// Adds received bytes and answers every frame they complete, in order.
    package mutating func consume(_ bytes: Data) throws(FrameCodecFault) -> [Frame] {
        var frames: [Frame] = []
        for body in try bodies.consume(bytes) {
            frames.append(try FrameCodec.decode(Frame.self, from: body))
        }
        return frames
    }
}

extension FrameCodec {
    /// Decodes one frame body.
    package static func decode<Frame: Decodable>(_ type: Frame.Type, from body: Data) throws(FrameCodecFault) -> Frame {
        do {
            return try PropertyListDecoder().decode(type, from: body)
        } catch {
            throw .undecodable
        }
    }
}

/// Why a frame could not cross a byte stream.
package enum FrameCodecFault: Error, Sendable, Equatable {
    /// The encoder refused the value.
    case unencodable
    /// The bytes are not a frame of the expected type.
    case undecodable
    /// A frame larger than `FrameCodec.maximumFrameBytes`.
    case tooLarge(Int)
}
