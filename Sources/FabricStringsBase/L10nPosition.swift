/// The one-based position of a template argument, as the `N` in `%N$@` (ES 1.8.13).
///
/// The grammar accepts only 1 to 99, so the type has exactly those cases and a position outside that range
/// cannot be built: `init(rawValue:)` returns `nil` for it. The parser and the generated base templates are
/// the only producers, and the formatter reaches an argument through `index`, which therefore cannot
/// overflow or go negative.
package enum L10nPosition: Int, Sendable, Hashable, CaseIterable {
    /// Positions 1 to 9.
    case p1 = 1, p2, p3, p4, p5, p6, p7, p8, p9

    /// Positions 10 to 19.
    case p10 = 10, p11, p12, p13, p14, p15, p16, p17, p18, p19

    /// Positions 20 to 29.
    case p20 = 20, p21, p22, p23, p24, p25, p26, p27, p28, p29

    /// Positions 30 to 39.
    case p30 = 30, p31, p32, p33, p34, p35, p36, p37, p38, p39

    /// Positions 40 to 49.
    case p40 = 40, p41, p42, p43, p44, p45, p46, p47, p48, p49

    /// Positions 50 to 59.
    case p50 = 50, p51, p52, p53, p54, p55, p56, p57, p58, p59

    /// Positions 60 to 69.
    case p60 = 60, p61, p62, p63, p64, p65, p66, p67, p68, p69

    /// Positions 70 to 79.
    case p70 = 70, p71, p72, p73, p74, p75, p76, p77, p78, p79

    /// Positions 80 to 89.
    case p80 = 80, p81, p82, p83, p84, p85, p86, p87, p88, p89

    /// Positions 90 to 99.
    case p90 = 90, p91, p92, p93, p94, p95, p96, p97, p98, p99

    /// The zero-based index of the argument in the argument list, from 0 for `%1$@` to 98 for `%99$@`.
    package var index: Int {
        rawValue - 1
    }
}
