import FabricTestTime

/// Random splits of a list into consecutive chunks.
extension Array {
    /// Consecutive non-empty chunks of `self`, cut at random points.
    func randomChunks(using generator: inout SplitMix64, maximum: Int) -> [[Element]] {
        var chunks: [[Element]] = []
        var start = startIndex
        while start < endIndex {
            let size = Int.random(in: 1...Swift.max(1, maximum), using: &generator)
            let end = Swift.min(start + size, endIndex)
            chunks.append(Array(self[start..<end]))
            start = end
        }
        return chunks
    }
}
