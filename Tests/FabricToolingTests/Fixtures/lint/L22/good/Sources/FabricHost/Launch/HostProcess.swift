import Foundation

/// FabricHost's control loop after commit 2298d472: a discarding group frees each child as it ends.
enum HostProcess {
    /// Reads control lines until the end of standard input.
    private static func readControl(_ controller: HostController) async {
        await withDiscardingTaskGroup { group in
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
