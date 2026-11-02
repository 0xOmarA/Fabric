import FabricAccount
import FabricCore
import Testing

/// The password-strength rule (`_index.md` "Password management"; EI 1.9): which requirements a candidate misses,
/// counted in characters of any script, and the `StrongPassword` that only a password meeting all of them becomes.
struct PasswordStrengthTests {
    /// Each requirement is judged on its own: a candidate missing exactly one names exactly that one.
    @Test func eachMissingRequirementIsNamedAlone() {
        // Arrange
        let candidates: [(String, PasswordRequirement)] = [
            ("Abc1!xy", .minimumLength), ("ABCDEFG1!", .lowercaseLetter), ("abcdefg1!", .uppercaseLetter), ("Abcdefgh!", .digit),
            ("Abcdefg1", .symbol),
        ]

        // Act
        let verdicts = candidates.map { PasswordStrength(assessing: $0.0) }

        // Assert
        #expect(verdicts == candidates.map { .weak(PasswordShortfall([$0.1])!) })
    }

    /// Letters and numbers of other scripts count by their Unicode properties, and the length is counted in
    /// characters the user sees: eight accented or Greek characters are long enough although they take more bytes.
    @Test func nonASCIILettersAndNumbersCountByTheirUnicodeProperties() {
        // Arrange
        let candidates = ["Ωmega٣ß!", "ÉCOLE١!x", "żółw-Ż٢", "日本語のパスワ1A!", "Ünïcödé"]

        // Act
        let verdicts = candidates.map { PasswordStrength(assessing: $0) }

        // Assert
        #expect(
            verdicts == [
                .strong, .strong, .weak(PasswordShortfall([.minimumLength])!), .weak(PasswordShortfall([.lowercaseLetter])!),
                .weak(PasswordShortfall([.minimumLength, .digit, .symbol])!),
            ])
    }

    /// Combining marks and emoji are one character each, as the user counts them, so a password of seven visible
    /// characters is short however many scalars it holds; a space is a symbol.
    @Test func lengthCountsGraphemesAndASpaceIsASymbol() {
        // Arrange
        let sevenVisible = "Ae\u{301}1👩‍👩‍👧xy!"
        let withSpace = "Correct horse 9"

        // Act
        let short = PasswordStrength(assessing: sevenVisible)
        let spaced = PasswordStrength(assessing: withSpace)

        // Assert
        #expect(sevenVisible.unicodeScalars.count > PasswordStrength.minimumLength)
        #expect(short == .weak(PasswordShortfall([.minimumLength])!))
        #expect(spaced == .strong)
    }

    /// A strong password becomes a `StrongPassword` wrapping the typed text; a weak one throws its shortfall, so no
    /// request can be built from it. A shortfall is never empty and keeps the requirements' order.
    @Test func onlyAStrongPasswordBecomesAStrongPassword() throws {
        // Arrange
        let strong = "Abcdef1!"
        let weak = "password"

        // Act
        let made = try StrongPassword(strong)
        let refused: PasswordShortfall?
        do throws(PasswordShortfall) {
            _ = try StrongPassword(weak)
            refused = nil
        } catch {
            refused = error
        }

        // Assert
        #expect(made.passphrase == Passphrase(strong))
        #expect(refused?.unmet == [.uppercaseLetter, .digit, .symbol])
        #expect(PasswordShortfall([PasswordRequirement]()) == nil)
        #expect(PasswordShortfall([.symbol, .minimumLength])?.unmet == [.minimumLength, .symbol])
        #expect(!String(describing: made).contains(strong))
        #expect(!String(reflecting: made).contains(strong))
    }
}
