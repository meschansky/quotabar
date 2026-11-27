import Foundation
import XCTest
@testable import QuotaBar

final class OpenDesignProviderTests: XCTestCase {
    private let response = Data("""
        {"codingPlan":{"eligible":true,"windows":[
          {"durationSeconds":604800,"usedCredits":859,"limitCredits":1000,
           "resetsAt":"2026-11-30T16:03:33.000Z"},
          {"durationSeconds":18000,"usedCredits":"64.14","limitCredits":"1000",
           "resetsAt":"2026-11-27T17:03:33Z"}
        ]}}
        """.utf8)

    func testPreflightMapsBothMeasuredWindowsAndResetDates() throws {
        let windows = try OpenDesignProvider.parseUsage(response)
        XCTAssertEqual(windows.map(\.label), ["5h", "week"])
        XCTAssertEqual(windows[0].usedPercent, 6.414, accuracy: 0.00001)
        XCTAssertEqual(windows[1].usedPercent, 85.9, accuracy: 0.00001)
        XCTAssertEqual(windows.map(\.resetsAt), [
            ISO8601.date(from: "2026-11-27T17:03:33Z"),
            ISO8601.date(from: "2026-11-30T16:03:33Z"),
        ])
        XCTAssertTrue(windows.allSatisfy { !$0.approximate })
    }

    func testUnavailablePlanDoesNotProduceZeroUsage() {
        let data = Data(#"{"codingPlan":{"eligible":false,"windows":[]}}"#.utf8)
        XCTAssertThrowsError(try OpenDesignProvider.parseUsage(data))
    }

    func testInvalidLimitDoesNotProduceZeroUsage() {
        let data = Data("""
            {"codingPlan":{"eligible":true,"windows":[
              {"durationSeconds":18000,"usedCredits":"0","limitCredits":"0"}
            ]}}
            """.utf8)
        XCTAssertThrowsError(try OpenDesignProvider.parseUsage(data))
    }
}
