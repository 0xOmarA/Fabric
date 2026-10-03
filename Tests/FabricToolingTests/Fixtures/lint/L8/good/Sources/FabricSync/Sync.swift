/// Group children are not task roots.
func start() async { await withTaskGroup(of: Int.self) { group in group.addTask { 1 } } }
