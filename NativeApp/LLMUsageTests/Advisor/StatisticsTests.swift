import XCTest
@testable import LLMUsage

final class StatisticsTests: XCTestCase {

    func testPercentileMatchesTheReferenceImplementation() throws {
        for testCase in try loadAdvisorCases().percentile {
            assertClose(Statistics.percentile(testCase.values, p: testCase.p),
                        testCase.expected, testCase.name)
        }
    }

    func testPercentileOfAnEmptyListIsUnknowable() {
        XCTAssertNil(Statistics.percentile([], p: 50))
    }

    func testPercentileOfOneValueIsThatValue() {
        XCTAssertEqual(Statistics.percentile([7], p: 90), 7)
    }

    func testPercentileInterpolatesLinearly() throws {
        let values: [Double] = [1, 2, 3, 4]
        // k = 3 * 0.25 = 0.75 → 1 + (2 - 1) * 0.75
        XCTAssertEqual(try XCTUnwrap(Statistics.percentile(values, p: 25)),
                       1.75, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Statistics.percentile(values, p: 50)),
                       2.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Statistics.percentile(values, p: 0)), 1)
        XCTAssertEqual(try XCTUnwrap(Statistics.percentile(values, p: 100)), 4)
    }

    func testPercentileSortsItsInput() {
        XCTAssertEqual(Statistics.percentile([4, 1, 3, 2], p: 0), 1)
        XCTAssertEqual(Statistics.percentile([4, 1, 3, 2], p: 100), 4)
    }

    func testMedianOfEvenAndOddCounts() {
        XCTAssertEqual(Statistics.median([3, 1, 2]), 2)
        XCTAssertEqual(Statistics.median([4, 1, 3, 2]), 2.5)
        XCTAssertEqual(Statistics.median([5]), 5)
        XCTAssertNil(Statistics.median([]))
    }

    // Python's round() breaks ties to even; Swift's default rounds away from
    // zero. Percentages shown to the user must match the reference exactly.
    func testRoundingBreaksTiesToEven() {
        XCTAssertEqual(Statistics.roundHalfToEven(0.5), 0)
        XCTAssertEqual(Statistics.roundHalfToEven(1.5), 2)
        XCTAssertEqual(Statistics.roundHalfToEven(2.5), 2)
        XCTAssertEqual(Statistics.roundHalfToEven(-1.5), -2)
        XCTAssertEqual(Statistics.roundHalfToEven(3.7), 4)
    }
}
