import FabricJSON
import FabricPresentation
import FabricSync
import Testing

/// The pinned grid's orders (`tags.md`, `tag.yaml`: an `order` in [0, 1]; DESIGN [C2]): Pin appends after the last
/// ordered pin and a drop lands between its neighbours, always strictly between them and inside [0, 1], and asks for
/// renumbering when no such number exists.
@Suite
struct PinOrderTests {
    /// The number a placement writes; `nil` when it asks for renumbering.
    static func number(_ placement: PinPlacement) -> Double? {
        guard case .order(let order) = placement else {
            return nil
        }
        return order.number.double()
    }

    /// The first pin of an empty grid goes in the middle; the next one midway between the last and 1.
    @Test func appendingAfterNoPinsGivesAHalfAndAfterAHalfGivesThreeQuarters() {
        // Arrange
        let empty: [Double] = []
        let one = [0.5]
        let several = [0.25, 0.75, 0.5]

        // Act
        let first = Self.number(PinOrder.appending(after: empty))
        let second = Self.number(PinOrder.appending(after: one))
        let afterSeveral = Self.number(PinOrder.appending(after: several))

        // Assert
        #expect(first == 0.5)
        #expect(second == 0.75)
        #expect(afterSeveral == 0.875)
    }

    /// A drop lies strictly between the tiles on either side of it; no tile before is the grid's start (0) and none
    /// after is its end (1).
    @Test func dropLandsStrictlyBetweenItsNeighbours() throws {
        // Arrange
        let cases: [(before: Double?, after: Double?)] = [(nil, 0.2), (0.2, 0.3), (0.9, nil), (nil, nil)]

        // Act
        let placed = cases.map { Self.number(PinOrder.between($0.before, $0.after)) }

        // Assert
        for (neighbours, number) in zip(cases, placed) {
            let value = try #require(number)
            #expect(value > (neighbours.before ?? 0))
            #expect(value < (neighbours.after ?? 1))
            #expect((0...1).contains(value))
        }
    }

    /// Where no number lies strictly inside the gap and inside [0, 1] (a last pin at 1 or above, equal or reversed
    /// neighbours, a gap a `Double` cannot split, a first tile at 0 or below, an order that is not finite), the
    /// answer is to renumber, never an order outside the range or equal to a neighbour.
    @Test func noRoomInTheGapAsksForRenumbering() {
        // Arrange
        let tiny = 0.5
        let next = tiny.nextUp

        // Act
        let placements = [
            PinOrder.appending(after: [1]), PinOrder.appending(after: [0.2, 1.5]), PinOrder.between(0.4, 0.4), PinOrder.between(0.6, 0.4),
            PinOrder.between(tiny, next), PinOrder.between(nil, 0), PinOrder.between(-2, -1), PinOrder.appending(after: [Double.infinity]),
        ]

        // Assert
        #expect(placements.allSatisfy { $0 == .renumber })
    }

    /// Orders other clients wrote below 0 still leave room above them: the answer lies inside [0, 1].
    @Test func appendingAfterAnOrderBelowZeroStaysInsideTheRange() throws {
        // Arrange
        let received = [-0.4]

        // Act
        let placed = try #require(Self.number(PinOrder.appending(after: received)))

        // Assert
        #expect(placed > -0.4)
        #expect((0...1).contains(placed))
    }
}
