package import Foundation

/// The Electron fuses of an application (agent access 3.5 step 6): an Electron app whose RunAsNode or
/// EnableNodeOptionsEnvironmentVariable fuse is on can be run as Node by any program through Launch Services, so it is
/// presented as a `.program`. The fuse wire follows Electron's sentinel in the framework binary: one version byte,
/// one length byte, then one byte per fuse (`0` off, `1` on, `r` removed). This can only add a warning.
package enum ElectronFuses {
    /// The sentinel Electron writes before the fuse wire.
    static let sentinel = Array("dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX".utf8)
    /// The wire version this reader knows.
    static let wireVersion: UInt8 = 1
    /// The RunAsNode fuse's position.
    static let runAsNode = 0
    /// The EnableNodeOptionsEnvironmentVariable fuse's position.
    static let nodeOptions = 2

    /// The fuse state of a framework binary, read in chunks so a large binary is never held whole.
    package static func read(frameworkBinary url: URL) -> FuseState {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .unreadable
        }
        defer { try? handle.close() }
        var carry: [UInt8] = []
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            let window = carry + Array(chunk)
            if let state = wire(in: window, more: { (try? handle.read(upToCount: 64)).map(Array.init) ?? [] }) {
                return state
            }
            carry = Array(window.suffix(sentinel.count + 64))
        }
        return .unreadable
    }

    /// The state after the sentinel in `bytes`, reading `more` when the wire runs past the window; `nil` when the
    /// sentinel is not in the window.
    static func wire(in bytes: [UInt8], more: () -> [UInt8]) -> FuseState? {
        guard let start = firstIndex(of: sentinel, in: bytes) else {
            return nil
        }
        var tail = Array(bytes[(start + sentinel.count)...])
        if tail.count < 2 + nodeOptions + 1 {
            tail += more()
        }
        return decode(wire: tail)
    }

    /// Decodes the bytes that follow the sentinel.
    package static func decode(wire: [UInt8]) -> FuseState {
        guard wire.count >= 2, wire[0] == wireVersion else {
            return .unreadable
        }
        let length = Int(wire[1])
        guard length > nodeOptions, wire.count >= 2 + length else {
            return .unreadable
        }
        let fuses = wire[2..<(2 + length)]
        guard fuses.allSatisfy({ $0 == UInt8(ascii: "0") || $0 == UInt8(ascii: "1") || $0 == UInt8(ascii: "r") }) else {
            return .unreadable
        }
        let on = { (position: Int) in fuses[fuses.startIndex + position] == UInt8(ascii: "1") }
        return on(runAsNode) || on(nodeOptions) ? .runnableAsNode : .closed
    }

    /// The first index of `needle` in `haystack`.
    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count, let first = needle.first else {
            return nil
        }
        var index = 0
        while index <= haystack.count - needle.count {
            if haystack[index] == first, haystack[index..<(index + needle.count)].elementsEqual(needle) {
                return index
            }
            index += 1
        }
        return nil
    }
}

/// What the fuses say.
package enum FuseState: Sendable, Hashable {
    /// RunAsNode and NODE_OPTIONS are off.
    case closed
    /// RunAsNode or NODE_OPTIONS is on.
    case runnableAsNode
    /// The wire could not be read: treated as runnable.
    case unreadable
}
