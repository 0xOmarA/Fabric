enum Reads {
    static let query = """
        SELECT body FROM event WHERE room = ?
        """
}
