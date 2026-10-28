/// Runs the loops until cancelled.
func runLoops() async {
    await withDiscardingTaskGroup { group in
        group.addTask {}
    }
    try? await withThrowingDiscardingTaskGroup { group in
        group.addTask {}
    }
}
