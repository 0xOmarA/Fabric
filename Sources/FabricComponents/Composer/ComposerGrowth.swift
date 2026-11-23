package import AppKit

/// Moves the composer and transcript frames together so the inter-view gap is constant through a wrap.
package enum ComposerGrowth {
    /// Applies both destinations in the same animation context. A zero duration updates live frames immediately.
    package static func place(
        composer: NSView, at composerFrame: CGRect, transcript: NSView, at transcriptFrame: CGRect, duration: TimeInterval
    ) {
        guard composer.frame != composerFrame || transcript.frame != transcriptFrame else {
            return
        }
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = .init(name: .easeOut)
                composer.animator().frame = composerFrame
                transcript.animator().frame = transcriptFrame
            }
        } else {
            composer.frame = composerFrame
            transcript.frame = transcriptFrame
        }
    }
}
