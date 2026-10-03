// W0-11 baseline: the same headless process shape linking AppKit only, which the headless role needs for its
// run loop and activation policy (PN 1.2.4).
import AppKit

NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
