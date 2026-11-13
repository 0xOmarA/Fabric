package import Foundation

/// The Unix-socket calls of the acceptance driver's in-app backend: FabricPlatform's unsafe island for it (BB 1.6).
///
/// The listener must know the user of each peer before it answers (`getpeereid`), and only the socket's descriptor
/// carries that: Network.framework never hands one out, so the socket is a BSD socket, and `bind`, `connect`,
/// `socketpair`, `getpeereid`, `read` and `write` take pointers. Each call exists once here; descriptors, paths, user ids and bytes
/// leave the file as plain Swift values.
///
/// ```swift
/// let listening = try SuiteDriverSocket.listen(at: path)
/// while let peer = SuiteDriverSocket.accept(listening) { _ = SuiteDriverSocket.peerUser(peer) }
/// ```
///
/// Safety: the address is a local `sockaddr_un` whose path is checked to fit `sun_path` with its terminating zero
/// before it is copied in, and `bind` and `connect` are told that structure's size; `socketpair` writes a local array
/// of two descriptors; `getpeereid` writes two local
/// integers; every `read` and `write` is given the length of the buffer it reads into or writes from, and each buffer
/// lives for the length of its call.
package enum SuiteDriverSocket {
    /// The longest socket path `sun_path` holds, without its terminating zero.
    package static let longestPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// A listening stream socket bound at `path`, closed on exec.
    package static func listen(at path: String) throws(SuiteDriverSocketFailure) -> Int32 {
        guard var address = address(of: path) else {
            throw .pathTooLong
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw .failed(errno: errno)
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) { pointer in
            unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                unsafe bind(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(descriptor, 16) == 0 else {
            let failure = errno
            Darwin.close(descriptor)
            throw .failed(errno: failure)
        }
        return descriptor
    }

    /// A connection to the socket at `path`, or nil when nothing listens there.
    package static func connect(to path: String) -> Int32? {
        guard var address = address(of: path) else {
            return nil
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            return nil
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                unsafe Darwin.connect(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Two connected stream sockets (`socketpair`), or nil when the kernel refused.
    package static func pair() -> (Int32, Int32)? {
        var ends: [Int32] = [-1, -1]
        let made = ends.withUnsafeMutableBufferPointer { buffer in
            unsafe socketpair(AF_UNIX, SOCK_STREAM, 0, buffer.baseAddress)
        }
        guard made == 0 else {
            return nil
        }
        return (ends[0], ends[1])
    }

    /// The next connection on `listening`, waiting for it; nil once the listening socket is shut down or closed.
    package static func accept(_ listening: Int32) -> Int32? {
        while true {
            let peer = Darwin.accept(listening, nil, nil)
            if peer >= 0 {
                _ = fcntl(peer, F_SETFD, FD_CLOEXEC)
                return peer
            }
            guard errno == EINTR || errno == ECONNABORTED else {
                return nil
            }
        }
    }

    /// The user id of the process at the other end of `connection`, as the kernel recorded it when it connected.
    package static func peerUser(_ connection: Int32) -> uid_t? {
        var user = uid_t.max
        var group = gid_t.max
        guard unsafe getpeereid(connection, &user, &group) == 0 else {
            return nil
        }
        return user
    }

    /// The bytes `connection` sends up to its first newline (not included), its end, or `limit` bytes.
    package static func readLine(_ connection: Int32, limit: Int) -> Data {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while received.count < limit {
            let count = chunk.withUnsafeMutableBytes { buffer in
                unsafe Darwin.read(connection, buffer.baseAddress, buffer.count)
            }
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0 else {
                break
            }
            received.append(contentsOf: chunk[0..<count])
            if let end = received.firstIndex(of: UInt8(ascii: "\n")) {
                return received[received.startIndex..<end]
            }
        }
        return received
    }

    /// Everything `connection` sends until it closes, up to `limit` bytes.
    package static func readAll(_ connection: Int32, limit: Int) -> Data {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while received.count < limit {
            let count = chunk.withUnsafeMutableBytes { buffer in
                unsafe Darwin.read(connection, buffer.baseAddress, buffer.count)
            }
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0 else {
                break
            }
            received.append(contentsOf: chunk[0..<count])
        }
        return received
    }

    /// Writes all of `data` to `connection`; false when the peer went away first.
    @discardableResult
    package static func write(_ data: Data, to connection: Int32) -> Bool {
        var sent = 0
        while sent < data.count {
            let count = unsafe data.withUnsafeBytes { buffer in
                unsafe Darwin.write(connection, buffer.baseAddress.map { unsafe $0 + sent }, buffer.count - sent)
            }
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0 else {
                return false
            }
            sent += count
        }
        return true
    }

    /// Shuts `descriptor` down both ways, which wakes a thread waiting in `accept` on it, and closes it.
    package static func close(_ descriptor: Int32) {
        _ = shutdown(descriptor, SHUT_RDWR)
        _ = Darwin.close(descriptor)
    }

    /// The address of `path`, or nil when the path does not fit `sun_path`.
    private static func address(of path: String) -> sockaddr_un? {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= longestPath, !bytes.contains(0) else {
            return nil
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() {
                unsafe buffer[index] = byte
            }
        }
        return address
    }
}

/// Why a socket call failed.
package enum SuiteDriverSocketFailure: Error, Equatable, Sendable {
    /// The path does not fit a Unix socket address.
    case pathTooLong
    /// The kernel refused with `errno`.
    case failed(errno: Int32)
}
