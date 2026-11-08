@testable import FabricTextLayout

/// The goldens of `MathsCorpusTests`, recorded on this machine's macOS 27 fonts and reviewed once against TeX's
/// placement of the same sources; recorded again when the body face became Lato (DESIGN.md principle 19), with STIX
/// Two Math in its cascade, which moved only the text glyphs' advances (`sin`, digits, brackets) and what follows them.
enum MathsCorpusGoldens {
    /// The corpus with its goldens.
    static let cases: [MathsCorpusTests.Case] = [
        MathsCorpusTests.Case(
            source: #"\sin(x)=\frac{a}{b}"#, mode: .inline,
            golden: #"""
                box w=53.1 h=10.1 d=4.6
                g 73+69+6e s=13.0 at=0.0,0.0
                g 28 s=13.0 at=16.0,0.0
                g 1d465 s=13.0 at=19.5,0.0
                g 29 s=13.0 at=26.7,0.0
                g 3d s=13.0 at=33.8,0.0
                r at=46.5,4.1 size=5.1x0.5
                g 1d44e s=9.1 at=46.5,5.3
                g 1d44f s=9.1 at=46.7,-4.5
                """#),
        MathsCorpusTests.Case(
            source: #"E = mc^2"#, mode: .inline,
            golden: #"""
                box w=44.8 h=11.3 d=0.2
                g 1d438 s=13.0 at=0.0,0.0
                g 3d s=13.0 at=11.6,0.0
                g 1d45a s=13.0 at=22.7,0.0
                g 1d450 s=13.0 at=33.5,0.0
                g 32 s=9.1 at=38.9,4.7
                """#),
        MathsCorpusTests.Case(
            source: #"a^2 + b^2 = c^2"#, mode: .display,
            golden: #"""
                box w=65.2 h=12.0 d=0.2
                g 1d44e s=13.0 at=0.0,0.0
                g 32 s=9.1 at=7.2,5.4
                g 2b s=13.0 at=16.0,0.0
                g 1d44f s=13.0 at=26.5,0.0
                g 32 s=9.1 at=33.2,5.4
                g 3d s=13.0 at=42.7,0.0
                g 1d450 s=13.0 at=53.9,0.0
                g 32 s=9.1 at=59.3,5.4
                """#),
        MathsCorpusTests.Case(
            source: #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#, mode: .display,
            golden: #"""
                box w=108.2 h=20.8 d=9.1
                g 1d465 s=13.0 at=0.0,0.0
                g 3d s=13.0 at=10.9,0.0
                r at=23.6,4.1 size=83.0x0.5
                g 2212 s=13.0 at=23.6,8.8
                g 1d44f s=13.0 at=31.1,8.8
                g b1 s=13.0 at=40.8,8.8
                p x=51.1...53.6 y=12.6...14.2
                p x=52.8...56.6 y=7.4...14.2
                p x=55.8...60.8 y=7.5...20.4
                r at=60.3,19.8 size=46.4x0.5
                g 1d44f s=13.0 at=60.5,8.8
                g 32 s=9.1 at=67.2,12.6
                g 2212 s=13.0 at=76.1,8.8
                g 34 s=13.0 at=86.5,8.8
                g 1d44e s=13.0 at=94.0,8.8
                g 1d450 s=13.0 at=101.2,8.8
                g 32 s=13.0 at=57.7,-8.9
                g 1d44e s=13.0 at=65.3,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"e^{i\pi} + 1 = 0"#, mode: .inline,
            golden: #"""
                box w=57.6 h=10.8 d=0.2
                g 1d452 s=13.0 at=0.0,0.0
                g 1d456 s=9.1 at=5.5,4.7
                g 1d70b s=9.1 at=8.0,4.7
                g 2b s=13.0 at=17.3,0.0
                g 31 s=13.0 at=27.7,0.0
                g 3d s=13.0 at=38.9,0.0
                g 30 s=13.0 at=50.0,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\sum_{k=1}^{n} k = \frac{n(n+1)}{2}"#, mode: .display,
            golden: #"""
                box w=84.9 h=21.7 d=14.8
                g 2211 s=13.0 at=0.7,-1.2 scale=1.6x1.6
                g 1d45b s=9.1 at=5.1,16.1
                g 1d458 s=9.1 at=0.0,-13.4
                g 3d s=9.1 at=4.9,-13.4
                g 31 s=9.1 at=10.1,-13.4
                g 1d458 s=13.0 at=17.6,0.0
                g 3d s=13.0 at=28.1,0.0
                r at=40.8,4.1 size=42.5x0.5
                g 1d45b s=13.0 at=40.8,8.8
                g 28 s=13.0 at=48.2,8.8
                g 1d45b s=13.0 at=51.6,8.8
                g 2b s=13.0 at=61.9,8.8
                g 31 s=13.0 at=72.3,8.8
                g 29 s=13.0 at=79.8,8.8
                g 32 s=13.0 at=58.3,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#, mode: .display,
            golden: #"""
                box w=90.7 h=19.5 d=10.6
                g 222b s=13.0 at=0.0,-5.0 scale=1.3x2.2
                g 221e s=9.1 at=8.5,15.3
                g 30 s=9.1 at=8.5,-10.5
                g 1d452 s=13.0 at=18.1,0.0
                g 2212 s=9.1 at=23.6,5.4
                g 1d465 s=9.1 at=28.9,5.4
                g 32 s=6.5 at=33.9,8.7
                g 1d451 s=13.0 at=41.2,0.0
                g 1d465 s=13.0 at=48.4,0.0
                g 3d s=13.0 at=59.3,0.0
                r at=72.0,4.1 size=17.1x0.5
                p x=71.9...74.2 y=10.8...12.2
                p x=73.6...77.2 y=7.3...12.2
                p x=76.4...81.1 y=7.5...16.2
                r at=80.6,15.6 size=8.5x0.5
                g 1d70b s=13.0 at=80.9,8.8
                g 32 s=13.0 at=76.8,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\lim_{x \to 0} \frac{\sin x}{x} = 1"#, mode: .display,
            golden: #"""
                box w=72.5 h=18.3 d=10.2
                g 6c+69+6d s=13.0 at=1.3,0.0
                g 1d465 s=9.1 at=0.0,-8.8
                g 2192 s=9.1 at=5.1,-8.8
                g 30 s=9.1 at=14.2,-8.8
                r at=23.2,4.1 size=25.4x0.5
                g 73+69+6e s=13.0 at=23.2,8.8
                g 1d465 s=13.0 at=41.4,8.8
                g 1d465 s=13.0 at=32.3,-8.9
                g 3d s=13.0 at=53.8,0.0
                g 31 s=13.0 at=65.0,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\binom{n}{k} = \frac{n!}{k!(n-k)!}"#, mode: .display,
            golden: #"""
                box w=81.7 h=19.9 d=11.2
                g 28 s=13.0 at=0.0,-6.2 scale=1.2x2.6
                g 1d45b s=13.0 at=4.0,8.8
                g 1d458 s=13.0 at=4.2,-8.9
                g 29 s=13.0 at=11.4,-6.2 scale=1.2x2.6
                g 3d s=13.0 at=19.0,0.0
                r at=31.7,4.1 size=48.5x0.5
                g 1d45b s=13.0 at=50.5,8.8
                g 21 s=13.0 at=57.9,8.8
                g 1d458 s=13.0 at=31.7,-8.9
                g 21 s=13.0 at=38.6,-8.9
                g 28 s=13.0 at=42.1,-8.9
                g 1d45b s=13.0 at=45.6,-8.9
                g 2212 s=13.0 at=55.8,-8.9
                g 1d458 s=13.0 at=66.3,-8.9
                g 29 s=13.0 at=73.2,-8.9
                g 21 s=13.0 at=76.7,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\left( \frac{a}{b} \right)^2"#, mode: .display,
            golden: #"""
                box w=23.9 h=19.6 d=9.1
                g 28 s=13.0 at=0.0,-3.9 scale=1.1x2.0
                r at=5.4,4.1 size=7.2x0.5
                g 1d44e s=13.0 at=5.4,8.8
                g 1d44f s=13.0 at=5.6,-8.9
                g 29 s=13.0 at=14.2,-3.9 scale=1.1x2.0
                g 32 s=9.1 at=18.0,13.0
                """#),
        MathsCorpusTests.Case(
            source: #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#, mode: .display,
            golden: #"""
                box w=35.3 h=20.0 d=11.2
                g 28 s=13.0 at=0.0,-5.2 scale=1.1x2.3
                g 1d44e s=13.0 at=3.9,9.0
                g 1d44f s=13.0 at=24.4,9.0
                g 1d450 s=13.0 at=4.9,-6.6
                g 1d451 s=13.0 at=24.2,-6.6
                g 29 s=13.0 at=31.4,-5.2 scale=1.1x2.3
                """#),
        MathsCorpusTests.Case(
            source: #"f(x) = \begin{cases} x^2 & x \ge 0 \\ -x & \text{otherwise} \end{cases}"#, mode: .display,
            golden: #"""
                box w=126.9 h=20.2 d=11.4
                g 1d453 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.5,0.0
                g 1d465 s=13.0 at=11.0,0.0
                g 29 s=13.0 at=18.2,0.0
                g 3d s=13.0 at=25.3,0.0
                g 7b s=13.0 at=36.5,-5.4 scale=1.1x2.4
                g 1d465 s=13.0 at=40.9,8.8
                g 32 s=9.1 at=48.2,13.6
                g 1d465 s=13.0 at=68.7,8.8
                g 2265 s=13.0 at=79.6,8.8
                g 30 s=13.0 at=90.8,8.8
                g 2212 s=13.0 at=40.9,-6.8
                g 1d465 s=13.0 at=48.5,-6.8
                g 6f+74+68+65+72+77+69+73+65 s=13.0 at=68.7,-6.8
                """#),
        MathsCorpusTests.Case(
            source: #"\nabla \cdot \vec{E} = \frac{\rho}{\varepsilon_0}"#, mode: .display,
            golden: #"""
                box w=56.4 h=15.2 d=10.9
                g 2207 s=13.0 at=0.0,0.0
                g 22c5 s=13.0 at=10.8,0.0
                g 1d438 s=13.0 at=19.5,0.0
                g 2192 s=9.8 at=18.6,9.0
                g 3d s=13.0 at=31.1,0.0
                r at=43.8,4.1 size=11.1x0.5
                g 1d70c s=13.0 at=45.7,9.0
                g 1d700 s=13.0 at=43.8,-8.9
                g 30 s=9.1 at=48.9,-10.9
                """#),
        MathsCorpusTests.Case(
            source: #"\forall \epsilon > 0\, \exists \delta > 0"#, mode: .inline,
            golden: #"""
                box w=73.9 h=9.4 d=0.2
                g 2200 s=13.0 at=0.0,0.0
                g 1d716 s=13.0 at=8.2,0.0
                g 3e s=13.0 at=17.1,0.0
                g 30 s=13.0 at=28.3,0.0
                g 2203 s=13.0 at=38.0,0.0
                g 1d6ff s=13.0 at=44.8,0.0
                g 3e s=13.0 at=55.2,0.0
                g 30 s=13.0 at=66.4,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\mathbb{R}^n \to \mathbb{C}"#, mode: .inline,
            golden: #"""
                box w=43.2 h=10.3 d=0.2
                g 211d s=13.0 at=0.0,0.0
                g 1d45b s=9.1 at=7.8,6.0
                g 2192 s=13.0 at=17.2,0.0
                g 2102 s=13.0 at=33.8,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\hat{H}\psi = E\psi"#, mode: .inline,
            golden: #"""
                box w=49.0 h=11.0 d=2.8
                g 1d43b s=13.0 at=0.0,0.0
                g 2c6 s=13.0 at=2.3,1.7
                g 1d713 s=13.0 at=9.8,0.0
                g 3d s=13.0 at=21.7,0.0
                g 1d438 s=13.0 at=32.8,0.0
                g 1d713 s=13.0 at=40.8,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\sqrt[3]{x} + \overline{z}"#, mode: .inline,
            golden: #"""
                box w=36.1 h=8.8 d=1.2
                p x=0.1...2.4 y=2.1...3.4
                p x=1.8...5.3 y=-1.5...3.4
                p x=4.6...9.3 y=-1.3...7.5
                r at=8.8,6.9 size=7.5x0.5
                g 1d465 s=13.0 at=9.1,0.0
                g 33 s=6.5 at=3.6,4.0
                g 2b s=13.0 at=19.2,0.0
                g 1d467 s=13.0 at=29.7,0.0
                r at=29.7,7.6 size=6.4x0.5
                """#),
        MathsCorpusTests.Case(
            source: #"P(A \mid B) = \frac{P(B \mid A)\,P(A)}{P(B)}"#, mode: .display,
            golden: #"""
                box w=126.0 h=18.9 d=10.8
                g 1d443 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.4,0.0
                g 1d434 s=13.0 at=10.9,0.0
                g 2223 s=13.0 at=23.3,0.0
                g 1d435 s=13.0 at=30.2,0.0
                g 29 s=13.0 at=37.9,0.0
                g 3d s=13.0 at=45.0,0.0
                r at=57.7,4.1 size=66.7x0.5
                g 1d443 s=13.0 at=57.7,8.8
                g 28 s=13.0 at=65.1,8.8
                g 1d435 s=13.0 at=68.6,8.8
                g 2223 s=13.0 at=79.9,8.8
                g 1d434 s=13.0 at=86.7,8.8
                g 29 s=13.0 at=95.6,8.8
                g 1d443 s=13.0 at=101.2,8.8
                g 28 s=13.0 at=108.6,8.8
                g 1d434 s=13.0 at=112.1,8.8
                g 29 s=13.0 at=120.9,8.8
                g 1d443 s=13.0 at=80.0,-8.9
                g 28 s=13.0 at=87.4,-8.9
                g 1d435 s=13.0 at=90.9,-8.9
                g 29 s=13.0 at=98.6,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\{ x \in \mathbb{Z} : x \bmod 2 = 0 \}"#, mode: .inline,
            golden: #"""
                box w=116.3 h=10.0 d=1.9
                g 7b s=13.0 at=0.0,0.0
                g 1d465 s=13.0 at=3.9,0.0
                g 2208 s=13.0 at=14.8,0.0
                g 2124 s=13.0 at=25.9,0.0
                g 3a s=13.0 at=37.3,0.0
                g 1d465 s=13.0 at=44.2,0.0
                g 6d+6f+64 s=13.0 at=54.3,0.0
                g 32 s=13.0 at=82.6,0.0
                g 3d s=13.0 at=93.7,0.0
                g 30 s=13.0 at=104.9,0.0
                g 7d s=13.0 at=112.4,0.0
                """#),
        MathsCorpusTests.Case(
            source: #"\begin{aligned} a &= b + c \\ &= d \end{aligned}"#, mode: .display,
            golden: #"""
                box w=47.4 h=21.9 d=13.2
                g 1d44e s=13.0 at=0.0,11.0
                g 3d s=13.0 at=10.8,11.0
                g 1d44f s=13.0 at=22.0,11.0
                g 2b s=13.0 at=31.6,11.0
                g 1d450 s=13.0 at=42.0,11.0
                g 3d s=13.0 at=10.8,-8.5
                g 1d451 s=13.0 at=22.0,-8.5
                """#),
        MathsCorpusTests.Case(
            source: #"f'(x) = \lim_{h\to0}\frac{f(x+h)-f(x)}{h}"#, mode: .display,
            golden: #"""
                box w=140.9 h=19.2 d=10.1
                g 1d453 s=13.0 at=0.0,0.0
                g 2032 s=9.1 at=7.5,5.4
                g 28 s=13.0 at=11.1,0.0
                g 1d465 s=13.0 at=14.6,0.0
                g 29 s=13.0 at=21.9,0.0
                g 3d s=13.0 at=28.9,0.0
                g 6c+69+6d s=13.0 at=41.1,0.0
                g 210e s=9.1 at=40.1,-8.8
                g 2192 s=9.1 at=44.7,-8.8
                g 30 s=9.1 at=53.8,-8.8
                r at=62.8,4.1 size=76.6x0.5
                g 1d453 s=13.0 at=62.8,9.1
                g 28 s=13.0 at=70.3,9.1
                g 1d465 s=13.0 at=73.7,9.1
                g 2b s=13.0 at=83.9,9.1
                g 210e s=13.0 at=94.3,9.1
                g 29 s=13.0 at=100.9,9.1
                g 2212 s=13.0 at=107.2,9.1
                g 1d453 s=13.0 at=117.6,9.1
                g 28 s=13.0 at=125.1,9.1
                g 1d465 s=13.0 at=128.6,9.1
                g 29 s=13.0 at=135.9,9.1
                g 210e s=13.0 at=97.8,-8.9
                """#),
        MathsCorpusTests.Case(
            source: #"\Gamma(n) = (n-1)! \quad \Big( \tfrac{1}{2} \Big)"#, mode: .inline,
            golden: #"""
                box w=107.9 h=13.9 d=5.2
                g 393 s=13.0 at=0.0,0.0
                g 28 s=13.0 at=7.1,0.0
                g 1d45b s=13.0 at=10.6,0.0
                g 29 s=13.0 at=17.9,0.0
                g 3d s=13.0 at=25.0,0.0
                g 28 s=13.0 at=36.2,0.0
                g 1d45b s=13.0 at=39.6,0.0
                g 2212 s=13.0 at=49.9,0.0
                g 31 s=13.0 at=60.3,0.0
                g 29 s=13.0 at=67.8,0.0
                g 21 s=13.0 at=71.3,0.0
                g 28 s=13.0 at=87.8,-2.1 scale=1.1x1.6
                r at=95.2,4.1 size=5.3x0.5
                g 31 s=9.1 at=95.2,5.1
                g 32 s=9.1 at=95.2,-4.5
                g 29 s=13.0 at=104.2,-2.1 scale=1.1x1.6
                """#),
    ]
}
