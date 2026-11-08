import FabricJSON
import FabricProtocol
import Testing

extension FabricProtocolSuite {
    /// `m.recent_emoji` totals as `recent_emoji.yaml` types them: a JSON number, non-negative and below 2^53, kept with
    /// the text it was written in.
    @Suite struct RecentEmojiTotalTests {
        /// A document whose total is written `19.0`, which the schema's `number` allows, decodes and encodes back to the
        /// same bytes.
        @Test func recentEmojiContentWithAFractionTextTotalRoundTripsByteEqual() throws {
            // Arrange
            let text = #"{"recent_emoji":[{"emoji":"x","total":19.0}]}"#

            // Act
            let content = try RecentEmojiContent(json: JSONDocument.parse(Array(text.utf8)).root)
            let encoded = content.jsonValue().encoded()

            // Assert
            #expect(String(decoding: encoded, as: UTF8.self) == text)
            #expect(content.recentEmoji.map(\.total.number.text) == ["19.0"])
        }

        /// Integer, fraction and exponent texts below 2^53 conform with their value; a negative value, 2^53, a fraction
        /// that rounds to 2^53 and an exponent beyond any double are refused with the reason.
        @Test func totalsConformByValueWhateverTheirSpelling() throws {
            // Arrange
            let conforming = ["0", "19", "19.0", "1e2", "1.5", "9007199254740991", "-0"]
            let refused = ["-3", "-0.5", "9007199254740992", "9007199254740991.9", "1e400"]

            // Act
            let magnitudes = try conforming.map { try RecentEmojiTotal(try JSONNumber($0)).magnitude }
            let numbers = try refused.map { try JSONNumber($0) }
            let errors = numbers.map { number -> RecentEmojiTotalError? in
                do throws(RecentEmojiTotalError) {
                    _ = try RecentEmojiTotal(number)
                    return nil
                } catch {
                    return error
                }
            }

            // Assert
            #expect(magnitudes == [.integral(0), .integral(19), .integral(19), .integral(100), .fractional(1.5), .integral(9_007_199_254_740_991), .integral(0)])
            #expect(
                errors == [
                    .negative("-3"), .negative("-0.5"), .tooLarge("9007199254740992"), .tooLarge("9007199254740991.9"), .tooLarge("1e400"),
                ])
        }

        /// One more use counts on from the value: integral totals as integer text, a fractional one as its value plus
        /// one, and 2^53 - 1 stays where it is; totals order by value, so `1e2` is more than `19.0`.
        @Test func incrementCountsOnFromTheValueAndStopsBelowTwoToThe53() throws {
            // Arrange
            let texts = ["19.0", "1e2", "1.5", "9007199254740990", "9007199254740991"]
            let totals = try texts.map { try RecentEmojiTotal(try JSONNumber($0)) }

            // Act
            let incremented = totals.map { $0.incremented().number.text }
            let ordered = totals.sorted().map(\.number.text)

            // Assert
            #expect(incremented == ["20", "101", "2.5", "9007199254740991", "9007199254740991"])
            #expect(ordered == ["1.5", "19.0", "1e2", "9007199254740990", "9007199254740991"])
        }
    }
}
