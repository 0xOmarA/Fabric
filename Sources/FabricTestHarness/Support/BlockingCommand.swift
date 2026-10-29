internal import Foundation

/// Runs a system tool to completion on the calling thread, for the few callers that cannot suspend.
///
/// Everything that can await uses `CommandRunner`, which holds no thread while the tool runs. The disk images of the
/// design scenes and of the disk-full tests (`DiskImage`, `OpenVolumeFiles`) are created in initialisers, released in
/// synchronous code and detached in a process exit hook, where no task can be awaited; they spawn `hdiutil` and
/// `lsof` here. No other caller may use it: `DiskImage` is to be replaced by in-process `ENOSPC` injection, and this
/// type goes with it.
enum BlockingCommand {
    /// Runs `executable` with `arguments` and returns its status and output.
    static func run(_ executable: String, _ arguments: [String]) throws(HarnessFailure) -> CommandRunner.Output {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            /* Process.run throws Cocoa errors; their text is the reason. */
            throw .launchFailed(name: executable, reason: "\(error)")
        }
        let standardOutput = output.fileHandleForReading.readDataToEndOfFile()
        let standardError = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandRunner.Output(
            status: process.terminationStatus, standardOutput: String(decoding: standardOutput, as: UTF8.self),
            standardError: String(decoding: standardError, as: UTF8.self))
    }
}
