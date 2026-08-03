import XCTest
@testable import QuotaBar

final class TokenEstimatorTests: XCTestCase {

    func testEstimatesFourBytesPerToken() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 4_000), 1_000)
    }

    /// Rounds up: a 1-byte file costs a token, not zero.
    func testRoundsPartialTokensUp() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 1), 1)
        XCTAssertEqual(TokenEstimator.tokens(bytes: 5), 2)
    }

    func testEmptyInputCostsNothing() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 0), 0)
        XCTAssertEqual(TokenEstimator.tokens(of: ""), 0)
    }

    /// Multi-byte characters are counted by UTF-8 bytes, not Character count.
    func testCountsUTF8BytesNotCharacters() {
        XCTAssertEqual(TokenEstimator.tokens(of: "😀😀😀😀"), 4) // 16 bytes
    }

    /// The ledger must never present always-loaded and on-invoke as one number.
    func testLedgerKeepsAlwaysAndOnInvokeSeparate() {
        let ledger = ContextLedger(items: [
            ContextItem(cli: .claude, kind: .skill, name: "a", detail: "",
                        path: URL(fileURLWithPath: "/a"),
                        alwaysTokens: 40, onInvokeTokens: 9_000,
                        enabled: true, scope: .global),
        ], scope: .global, measured: nil)

        XCTAssertEqual(ledger.alwaysTokens, 40)
        XCTAssertEqual(ledger.onInvokeTokens, 9_000)
    }

    func testDisabledItemsCostNothing() {
        let ledger = ContextLedger(items: [
            ContextItem(cli: .claude, kind: .pluginSkill, name: "off", detail: "",
                        path: URL(fileURLWithPath: "/off"),
                        alwaysTokens: 40, onInvokeTokens: 100,
                        enabled: false, scope: .global),
        ], scope: .global, measured: nil)

        XCTAssertEqual(ledger.alwaysTokens, 0)
        XCTAssertEqual(ledger.onInvokeTokens, 0)
    }
}
