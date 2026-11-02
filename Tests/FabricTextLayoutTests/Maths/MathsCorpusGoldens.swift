@testable import FabricTextLayout

/// The goldens of `MathsCorpusTests`, recorded on this machine's macOS 27 fonts (the system font with STIX Two Math
/// in its cascade) and reviewed once against TeX's placement of the same sources.
enum MathsCorpusGoldens {
    /// The corpus with its goldens.
    static let cases: [MathsCorpusTests.Case] = [
        MathsCorpusTests.Case(
            source: #"\sin(x)=\frac{a}{b}"#, mode: .inline,
            golden: #"""
                box w=57.9 h=9.7 d=4.6
                g 73+69+6e s=13.0 at=0.0,0.0
                g 28 s=13.0 at=17.4,0.0
                g 1d465 s=13.0 at=22.3,0.0
                g 29 s=13.0 at=29.5,0.0
                g 3d s=13.0 at=38.0,0.0
                r at=51.3,3.4 size=5.1x0.5
                g 1d44e s=9.1 at=51.3,5.1
                g 1d44f s=9.1 at=51.5,-4.5
                """#),
        MathsCorpusTests.Case(
            source: #"E = mc^2"#, mode: .inline,
            golden: #"""
                box w=45.8 h=11.3 d=0.2
                g 1d438 s=13.0 at=0.0,0.0
                g 3d s=13.0 at=11.6,0.0
                g 1d45a s=13.0 at=23.3,0.0
                g 1d450 s=13.0 at=34.1,0.0
                g 32 s=9.1 at=39.5,4.7
                """#),
        MathsCorpusTests.Case(
            source: #"a^2 + b^2 = c^2"#, mode: .display,
            golden: #"""
                box w=67.5 h=11.9 d=0.2
                g 1d44e s=13.0 at=0.0,0.0
                g 32 s=9.1 at=7.2,5.4
                g 2b s=13.0 at=16.4,0.0
                g 1d44f s=13.0 at=27.4,0.0
                g 32 s=9.1 at=34.1,5.4
                g 3d s=13.0 at=44.1,0.0
                g 1d450 s=13.0 at=55.8,0.0
                g 32 s=9.1 at=61.2,5.4
                """#),
        MathsCorpusTests.Case(
            source: #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#, mode: .display,
            golden: #"""
                box w=111.6 h=20.8 d=9.1
                g 1d465 s=13.0 at=0.0,0.0
                g 3d s=13.0 at=10.9,0.0
                r at=24.2,3.4 size=85.9x0.5
                g 2212 s=13.0 at=24.2,8.8
                g 1d44f s=13.0 at=32.3,8.8
                g b1 s=13.0 at=41.9,8.8
                p x=52.8...55.3 y=12.6...14.2
                p x=54.6...58.3 y=7.4...14.2
                p x=57.5...62.5 y=7.5...20.4
                r at=62.0,19.8 size=48.1x0.5
                g 1d44f s=13.0 at=62.2,8.8
                g 32 s=9.1 at=69.0,12.6
                g 2212 s=13.0 at=78.2,8.8
                g 34 s=13.0 at=89.2,8.8
                g 1d44e s=13.0 at=97.4,8.8
                g 1d450 s=13.0 at=104.7,8.8
                g 32 s=13.0 at=59.6,-8.9
                g 1d44e s=13.0 at=67.4,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"e^{i\pi} + 1 = 0"#, mode: .inline,
            golden: #"""
                box w=57.7 h=10.8 d=0.2
                g 1d452 s=13.0 at=0.0,0.0
                g 1d456 s=9.1 at=5.5,4.7
                g 1d70b s=9.1 at=8.0,4.7
                g 2b s=13.0 at=17.3,0.0
                g 31 s=13.0 at=28.3,0.0
                g 3d s=13.0 at=37.9,0.0
                g 30 s=13.0 at=49.6,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\sum_{k=1}^{n} k = \frac{n(n+1)}{2}"#, mode: .display,
            golden: #"""
                box w=87.0 h=21.0 d=15.4
                g 2211 s=13.0 at=0.8,-2.5 scale=1.7x1.7
                g 1d45b s=9.1 at=5.0,15.4
                g 1d458 s=9.1 at=0.0,-14.0
                g 3d s=9.1 at=4.9,-14.0
                g 31 s=9.1 at=10.7,-14.0
                g 1d458 s=13.0 at=17.3,0.0
                g 3d s=13.0 at=27.8,0.0
                r at=41.1,3.4 size=44.3x0.5
                g 1d45b s=13.0 at=41.1,8.8
                g 28 s=13.0 at=48.5,8.8
                g 1d45b s=13.0 at=53.3,8.8
                g 2b s=13.0 at=63.6,8.8
                g 31 s=13.0 at=74.6,8.8
                g 29 s=13.0 at=80.5,8.8
                g 32 s=13.0 at=59.4,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#, mode: .display,
            golden: #"""
                box w=94.4 h=19.1 d=11.3
                g 222b s=13.0 at=0.0,-5.7 scale=1.3x2.6
                g 221e s=9.1 at=9.0,14.6
                g 30 s=9.1 at=9.0,-11.2
                g 1d452 s=13.0 at=20.2,0.0
                g 2212 s=9.1 at=25.7,5.4
                g 1d465 s=9.1 at=31.6,5.4
                g 32 s=6.5 at=36.7,8.7
                g 1d451 s=13.0 at=44.3,0.0
                g 1d465 s=13.0 at=51.5,0.0
                g 3d s=13.0 at=62.4,0.0
                r at=75.7,3.4 size=17.1x0.5
                p x=75.6...77.9 y=10.8...12.2
                p x=77.3...80.9 y=7.3...12.2
                p x=80.1...84.8 y=7.5...16.2
                r at=84.4,15.6 size=8.5x0.5
                g 1d70b s=13.0 at=84.6,8.8
                g 32 s=13.0 at=80.4,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\lim_{x \to 0} \frac{\sin x}{x} = 1"#, mode: .display,
            golden: #"""
                box w=72.8 h=18.5 d=10.2
                g 6c+69+6d s=13.0 at=0.9,0.0
                g 1d465 s=9.1 at=0.0,-8.7
                g 2192 s=9.1 at=5.1,-8.7
                g 30 s=9.1 at=13.5,-8.7
                r at=23.1,3.4 size=26.8x0.5
                g 73+69+6e s=13.0 at=23.1,8.8
                g 1d465 s=13.0 at=42.6,8.8
                g 1d465 s=13.0 at=32.9,-8.9
                g 3d s=13.0 at=55.1,0.0
                g 31 s=13.0 at=66.8,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\binom{n}{k} = \frac{n!}{k!(n-k)!}"#, mode: .display,
            golden: #"""
                box w=90.0 h=19.2 d=11.8
                g 28 s=13.0 at=0.0,-5.9 scale=1.2x2.6
                g 1d45b s=13.0 at=5.7,8.8
                g 1d458 s=13.0 at=5.9,-8.9
                g 29 s=13.0 at=13.0,-5.9 scale=1.2x2.6
                g 3d s=13.0 at=22.3,0.0
                r at=35.6,3.4 size=52.8x0.5
                g 1d45b s=13.0 at=56.3,8.8
                g 21 s=13.0 at=63.7,8.8
                g 1d458 s=13.0 at=35.6,-8.9
                g 21 s=13.0 at=42.5,-8.9
                g 28 s=13.0 at=46.5,-8.9
                g 1d45b s=13.0 at=51.4,-8.9
                g 2212 s=13.0 at=61.6,-8.9
                g 1d458 s=13.0 at=72.6,-8.9
                g 29 s=13.0 at=79.5,-8.9
                g 21 s=13.0 at=84.4,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\left( \frac{a}{b} \right)^2"#, mode: .display,
            golden: #"""
                box w=27.3 h=18.2 d=9.1
                g 28 s=13.0 at=0.0,-3.4 scale=1.1x1.9
                r at=6.9,3.4 size=7.2x0.5
                g 1d44e s=13.0 at=6.9,8.8
                g 1d44f s=13.0 at=7.1,-8.9
                g 29 s=13.0 at=15.7,-3.4 scale=1.1x1.9
                g 32 s=9.1 at=21.0,11.7
                """#),
        MathsCorpusTests.Case(
            source: #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#, mode: .display,
            golden: #"""
                box w=38.6 h=19.3 d=11.9
                g 28 s=13.0 at=0.0,-4.9 scale=1.1x2.4
                g 1d44e s=13.0 at=5.6,8.4
                g 1d44f s=13.0 at=26.0,8.4
                g 1d450 s=13.0 at=6.5,-7.2
                g 1d451 s=13.0 at=25.8,-7.2
                g 29 s=13.0 at=33.0,-4.9 scale=1.1x2.4
                """#),
        MathsCorpusTests.Case(
            source: #"f(x) = \begin{cases} x^2 & x \ge 0 \\ -x & \text{otherwise} \end{cases}"#, mode: .display,
            golden: #"""
                box w=134.6 h=19.5 d=12.1
                g 1d453 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.5,0.0
                g 1d465 s=13.0 at=12.4,0.0
                g 29 s=13.0 at=19.7,0.0
                g 3d s=13.0 at=28.2,0.0
                g 7b s=13.0 at=39.9,-5.0 scale=1.1x2.4
                g 1d465 s=13.0 at=45.5,8.2
                g 32 s=9.1 at=52.7,12.9
                g 1d465 s=13.0 at=73.8,8.2
                g 2265 s=13.0 at=84.7,8.2
                g 30 s=13.0 at=96.4,8.2
                g 2212 s=13.0 at=45.5,-7.4
                g 1d465 s=13.0 at=53.6,-7.4
                g 6f+74+68+65+72+77+69+73+65 s=13.0 at=73.8,-7.4
                """#),
        MathsCorpusTests.Case(
            source: #"\nabla \cdot \vec{E} = \frac{\rho}{\varepsilon_0}"#, mode: .display,
            golden: #"""
                box w=60.8 h=15.1 d=11.0
                g 2207 s=13.0 at=0.0,0.0
                g 22c5 s=13.0 at=11.7,0.0
                g 1d438 s=13.0 at=22.7,0.0
                g 2192 s=9.8 at=22.2,8.7
                g 3d s=13.0 at=34.3,0.0
                r at=47.5,3.4 size=11.7x0.5
                g 1d70c s=13.0 at=49.8,8.8
                g 1d700 s=13.0 at=47.5,-8.9
                g 30 s=9.1 at=52.7,-10.9
                """#),
        MathsCorpusTests.Case(
            source: #"\forall \epsilon > 0\, \exists \delta > 0"#, mode: .inline,
            golden: #"""
                box w=76.2 h=9.4 d=0.2
                g 2200 s=13.0 at=0.0,0.0
                g 1d716 s=13.0 at=8.2,0.0
                g 3e s=13.0 at=17.1,0.0
                g 30 s=13.0 at=28.9,0.0
                g 2203 s=13.0 at=39.2,0.0
                g 1d6ff s=13.0 at=46.0,0.0
                g 3e s=13.0 at=56.3,0.0
                g 30 s=13.0 at=68.1,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\mathbb{R}^n \to \mathbb{C}"#, mode: .inline,
            golden: #"""
                box w=41.9 h=10.3 d=0.2
                g 211d s=13.0 at=0.0,0.0
                g 1d45b s=9.1 at=7.8,6.0
                g 2192 s=13.0 at=17.2,0.0
                g 2102 s=13.0 at=32.5,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\hat{H}\psi = E\psi"#, mode: .inline,
            golden: #"""
                box w=49.6 h=11.5 d=2.8
                g 1d43b s=13.0 at=0.0,0.0
                g 2c6 s=13.0 at=1.7,1.5
                g 1d713 s=13.0 at=9.8,0.0
                g 3d s=13.0 at=21.7,0.0
                g 1d438 s=13.0 at=33.4,0.0
                g 1d713 s=13.0 at=41.4,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\sqrt[3]{x} + \overline{z}"#, mode: .inline,
            golden: #"""
                box w=37.2 h=8.7 d=1.2
                p x=0.6...2.9 y=2.1...3.4
                p x=2.3...5.9 y=-1.5...3.4
                p x=5.1...9.8 y=-1.3...7.5
                r at=9.4,6.9 size=7.5x0.5
                g 1d465 s=13.0 at=9.6,0.0
                g 33 s=6.5 at=3.6,4.0
                g 2b s=13.0 at=19.8,0.0
                g 1d467 s=13.0 at=30.8,0.0
                r at=30.8,7.6 size=6.4x0.5
                """#),
        MathsCorpusTests.Case(
            source: #"P(A \mid B) = \frac{P(B \mid A)\,P(A)}{P(B)}"#, mode: .display,
            golden: #"""
                box w=135.0 h=18.4 d=11.2
                g 1d443 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.4,0.0
                g 1d434 s=13.0 at=12.3,0.0
                g 2223 s=13.0 at=24.7,0.0
                g 1d435 s=13.0 at=31.6,0.0
                g 29 s=13.0 at=39.3,0.0
                g 3d s=13.0 at=47.8,0.0
                r at=61.1,3.4 size=72.4x0.5
                g 1d443 s=13.0 at=61.1,8.8
                g 28 s=13.0 at=68.5,8.8
                g 1d435 s=13.0 at=73.4,8.8
                g 2223 s=13.0 at=84.7,8.8
                g 1d434 s=13.0 at=91.6,8.8
                g 29 s=13.0 at=100.4,8.8
                g 1d443 s=13.0 at=107.5,8.8
                g 28 s=13.0 at=114.9,8.8
                g 1d434 s=13.0 at=119.7,8.8
                g 29 s=13.0 at=128.6,8.8
                g 1d443 s=13.0 at=84.9,-8.9
                g 28 s=13.0 at=92.2,-8.9
                g 1d435 s=13.0 at=97.1,-8.9
                g 29 s=13.0 at=104.8,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\{ x \in \mathbb{Z} : x \bmod 2 = 0 \}"#, mode: .inline,
            golden: #"""
                box w=121.6 h=9.6 d=2.3
                g 7b s=13.0 at=0.0,0.0
                g 1d465 s=13.0 at=4.9,0.0
                g 2208 s=13.0 at=15.8,0.0
                g 2124 s=13.0 at=26.9,0.0
                g 3a s=13.0 at=38.3,0.0
                g 1d465 s=13.0 at=45.7,0.0
                g 6d+6f+64 s=13.0 at=55.9,0.0
                g 32 s=13.0 at=85.5,0.0
                g 3d s=13.0 at=96.9,0.0
                g 30 s=13.0 at=108.6,0.0
                g 7d s=13.0 at=116.7,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\begin{aligned} a &= b + c \\ &= d \end{aligned}"#, mode: .display,
            golden: #"""
                box w=48.6 h=21.2 d=13.9
                g 1d44e s=13.0 at=0.0,10.3
                g 3d s=13.0 at=10.8,10.3
                g 1d44f s=13.0 at=22.5,10.3
                g 2b s=13.0 at=32.2,10.3
                g 1d450 s=13.0 at=43.2,10.3
                g 3d s=13.0 at=10.8,-9.2
                g 1d451 s=13.0 at=22.5,-9.2
                """#),
        MathsCorpusTests.Case(
            source: #"f'(x) = \lim_{h\to0}\frac{f(x+h)-f(x)}{h}"#, mode: .display,
            golden: #"""
                box w=150.9 h=18.4 d=10.2
                g 1d453 s=13.0 at=0.0,0.0
                g 2032 s=9.1 at=7.5,5.4
                g 28 s=13.0 at=11.0,0.0
                g 1d465 s=13.0 at=15.9,0.0
                g 29 s=13.0 at=23.2,0.0
                g 3d s=13.0 at=31.7,0.0
                g 6c+69+6d s=13.0 at=44.0,0.0
                g 210e s=9.1 at=43.4,-8.7
                g 2192 s=9.1 at=48.0,-8.7
                g 30 s=9.1 at=56.4,-8.7
                r at=66.0,3.4 size=83.4x0.5
                g 1d453 s=13.0 at=66.0,8.8
                g 28 s=13.0 at=73.5,8.8
                g 1d465 s=13.0 at=78.4,8.8
                g 2b s=13.0 at=88.5,8.8
                g 210e s=13.0 at=99.5,8.8
                g 29 s=13.0 at=106.0,8.8
                g 2212 s=13.0 at=113.8,8.8
                g 1d453 s=13.0 at=124.8,8.8
                g 28 s=13.0 at=132.3,8.8
                g 1d465 s=13.0 at=137.2,8.8
                g 29 s=13.0 at=144.5,8.8
                g 210e s=13.0 at=104.4,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\Gamma(n) = (n-1)! \quad \Big( \tfrac{1}{2} \Big)"#, mode: .inline,
            golden: #"""
                box w=117.2 h=13.8 d=6.5
                g 393 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.2,0.0
                g 1d45b s=13.0 at=12.1,0.0
                g 29 s=13.0 at=19.5,0.0
                g 3d s=13.0 at=28.0,0.0
                g 28 s=13.0 at=39.7,0.0
                g 1d45b s=13.0 at=44.6,0.0
                g 2212 s=13.0 at=54.8,0.0
                g 31 s=13.0 at=65.8,0.0
                g 29 s=13.0 at=71.8,0.0
                g 21 s=13.0 at=76.6,0.0
                g 28 s=13.0 at=93.6,-2.5 scale=1.1x1.7
                r at=102.6,3.4 size=5.7x0.5
                g 31 s=9.1 at=103.2,5.1
                g 32 s=9.1 at=102.6,-4.5
                g 29 s=13.0 at=112.0,-2.5 scale=1.1x1.7
                """#),
    ]
}
