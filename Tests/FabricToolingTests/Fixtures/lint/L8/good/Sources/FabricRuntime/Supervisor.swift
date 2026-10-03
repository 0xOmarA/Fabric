/// A listed task root.
func start() { Task(priority: .utility) { await work() } }
