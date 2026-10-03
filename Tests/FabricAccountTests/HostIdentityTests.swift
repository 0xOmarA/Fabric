import FabricAccount
import Foundation
import Testing

/// The `HostIdentity` island (EI H1, backbone F20), checked against the system's own tools.
struct HostIdentityTests {
    /// `gethostuuid()` yields the IOPlatformUUID that `ioreg` reports, and the boot session is the UUID that
    /// `sysctl -n kern.bootsessionuuid` prints; both are stable across reads.
    @Test func hostUUIDAndBootSessionMatchIoregAndSysctl() throws {
        // Arrange
        let identity = HostIdentity()
        let ioreg = try SystemTool.output("/usr/sbin/ioreg", ["-rd1", "-c", "IOPlatformExpertDevice"])
        let sysctl = try SystemTool.output("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])

        // Act
        let host = try identity.hostUUID()
        let hostAgain = try identity.hostUUID()
        let session = try identity.bootSession()
        let sessionAgain = try identity.bootSession()

        // Assert
        let platformLine = ioreg.split(separator: "\n").first { $0.contains("\"IOPlatformUUID\"") } ?? ""
        let platformText = platformLine.split(separator: "\"").dropFirst(3).first.map(String.init) ?? ""
        #expect(SystemTool.uuidText(host.bytes) == platformText.uppercased())
        #expect(SystemTool.uuidText(session.bytes) == sysctl.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        #expect(host == hostAgain)
        #expect(session == sessionAgain)
    }
}

/// Runs read-only system tools and formats UUID bytes as they print them.
enum SystemTool {
    /// The standard output of `path` with `arguments`.
    static func output(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 16 bytes as an upper-case `8-4-4-4-12` UUID string.
    static func uuidText(_ bytes: [UInt8]) -> String {
        let hex = bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined()
        let groups = [8, 4, 4, 4, 12].reduce(into: (parts: [String](), rest: Substring(hex))) { state, length in
            state.parts.append(String(state.rest.prefix(length)))
            state.rest = state.rest.dropFirst(length)
        }
        return groups.parts.joined(separator: "-")
    }
}
