/// Starts an unowned task.
func start() { Task { await work() } }
