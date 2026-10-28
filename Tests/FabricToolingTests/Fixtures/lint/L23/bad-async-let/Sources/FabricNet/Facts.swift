/// Reads two facts side by side.
func facts() async -> Int {
    async let versions = 1
    async let (capabilities, media) = (2, 3)
    return await versions + capabilities + media
}
