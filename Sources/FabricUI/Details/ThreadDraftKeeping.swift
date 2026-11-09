extension ComposerController {
    /// Saves the composer's document as its draft now, the pending save after the 2 s wait dropped: the composer is
    /// about to be let go (the profile panel takes the thread card's slot, DESIGN.md 3.13.3), and a save still waiting
    /// would go with it, losing what was typed in the last 2 s.
    package func saveDraftNow() async {
        draftSaver.cancel()
        await saveDraft()
    }
}
