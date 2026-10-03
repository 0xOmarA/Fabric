internal import Foundation

/// Runs a system tool (`ps`, `lsappinfo`) and returns what it printed.
enum ToolRunner {
    /// The standard output of `executable` with `arguments`, or nothing when it could not start or failed. Output is
    /// read to its end before waiting, so a long listing cannot fill the pipe and block the tool.
    static func output(of executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
