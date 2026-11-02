/// The one constant the shell reads to choose between the floating and the edge-to-edge layout (DESIGN.md 2.9.12).
///
/// It is not a setting: no person chooses it. 2.9.12's rule sets it from `GlassScreenCheck` on a real screen: false
/// when item 2 (a seam of system material), 3 (corners that fight the window's) or 8 (traffic lights that collide with
/// the rail) fails, true otherwise. W14.16 sets it first from the probe shell, and W14.3 and W14.15 may change it by the
/// same rule, each with a change record; the value and its reason are BB 10.6's record for W14.16.
nonisolated package enum ShellLayout {
    /// Whether the cards may float on 8 pt gutters of field above `narrowWidth`.
    ///
    /// True: the probe shell's on-screen run has not been made (the Screen Recording grant of DESIGN.md 4.4 was missing
    /// when W14.16 ran its on-screen step), so no item 2, 3 or 8 failure stands against the default; 2.9.12's rule keeps
    /// the floating layout until a run shows one. See the change record for W14.16 in BB 10.6.
    package static let floatingAllowed = true
}
