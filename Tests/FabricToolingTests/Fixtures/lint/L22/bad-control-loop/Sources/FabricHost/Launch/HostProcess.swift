import Foundation

/// FabricHost's control loop as it was before commit 2298d472 (BB CR-W13-14): every control line ran in a child of a
/// plain task group that the loop never awaited, so each ended child stayed allocated for the host's life.
enum HostProcess {
    /// Reads control lines until the end of standard input, handling each in its own child task so a slow command
    /// never holds back the next one.
    private static func readControl(_ controller: HostController) async {
        await withTaskGroup(of: Void.self) { group in
            do {
                for try await line in FileHandle.standardInput.bytes.lines where !line.isEmpty {
                    group.addTask { await controller.handle(line: line) }
                }
            } catch {
                return
            }
        }
    }
}
