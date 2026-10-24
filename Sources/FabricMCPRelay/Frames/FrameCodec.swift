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

/// Collects bytes from a stream and cuts them into frames.
package struct FrameReader<Frame: Decodable>: Sendable {
    /// Bytes received and not yet decoded.
    private var buffer = Data()

    /// An empty reader.
    package init() {}

    /// Adds received bytes and answers every frame they complete, in order.
    package mutating func consume(_ bytes: Data) throws(FrameCodecFault) -> [Frame] {
        buffer.append(bytes)
        var frames: [Frame] = []
        let decoder = PropertyListDecoder()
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
            let body = buffer[(start + 4)..<(start + 4 + length)]
            do {
                frames.append(try decoder.decode(Frame.self, from: Data(body)))
            } catch {
                throw .undecodable
            }
            buffer = Data(buffer[(start + 4 + length)...])
        }
        return frames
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
