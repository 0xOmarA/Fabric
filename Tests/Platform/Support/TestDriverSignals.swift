import FabricTestChannel
import Foundation

/// The driver's answers waited for on signals only (DESIGN.md 4.2), for the glass checks: the request goes out like
/// `send`'s, and the wait ends on the write of the answer to `responses.jsonl` or on the driver's exit, never on a
/// clock of the suite's. The driver itself answers `timedOut` when the interface it drives does not respond within the
/// request's `timeout`, so every request gets an answer or the driver's exit.
extension TestDriver {
    /// Sends `command` and returns the driver's answer.
    func answer(to command: DriverCommand, timeout: Duration = .seconds(60)) async throws(PlatformCheckError) -> DriverResult {
        let request = DriverRequest(id: UUID().uuidString, timeoutMilliseconds: Int(timeout.components.seconds * 1000), command: command)
        do {
            let line = try JSONEncoder().encode(request) + Data("\n".utf8)
            let handle = try FileHandle(forWritingTo: requests)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            throw .fileFailed("cannot write the driver request: \(error)")
        }
        let responses = self.responses
        let answer = try await SignalWait.until(responses, orExitOf: status.pid) { () throws(PlatformCheckError) in
            try Self.responses(in: responses).last { $0.id == request.id }
        }
        guard let answer else {
            throw .processFailed("the test driver (pid \(status.pid)) exited while performing \(command)")
        }
        return answer.result
    }

    /// The driver's status now: its grants and whether the screen is locked.
    func statusBySignal() async throws(PlatformCheckError) -> DriverStatus {
        let result = try await answer(to: .status, timeout: .seconds(10))
        guard case .status(let report) = result else {
            throw .driverFailed("status: \(result)")
        }
        return report
    }

    /// Changes one display setting through System Settings and returns the change; anything else the driver answers is
    /// thrown with the answer.
    func change(_ setting: DisplaySetting) async throws(PlatformCheckError) -> SettingChange {
        let result = try await answer(to: .setDisplaySetting(setting: setting), timeout: .seconds(60))
        guard case .changed(let change) = result else {
            throw .driverFailed("setDisplaySetting \(setting): \(result)")
        }
        return change
    }
}
