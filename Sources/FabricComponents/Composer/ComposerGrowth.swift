package import AppKit

/// Applies an editor's new viewport and the adjacent transcript in the same layout pass as the keystroke.
package enum ComposerGrowth {
    /// Only the frames affected by this change need a layout.
    package static func place(composer: NSView, at composerFrame: CGRect, transcript: NSView, at transcriptFrame: CGRect) {
        if composer.frame != composerFrame { composer.frame = composerFrame }
        if transcript.frame != transcriptFrame { transcript.frame = transcriptFrame }
    }
}
