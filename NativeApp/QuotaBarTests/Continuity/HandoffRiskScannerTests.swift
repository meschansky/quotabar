import XCTest
@testable import QuotaBar

final class HandoffRiskScannerTests: XCTestCase {

    private let scanner = HandoffRiskScanner()

    func testDetectsPossibleAPIKey() {
        let risks = scanner.scan("Use sk-abcdefghijklmnopqrstuvwxyz123456")
        XCTAssertTrue(risks.contains(.possibleAPIKey))
    }

    func testDetectsBearerToken() {
        let risks = scanner.scan("Authorization: Bearer abcdefghijklmnop")
        XCTAssertTrue(risks.contains(.possibleBearerToken))
    }

    func testDetectsPrivateKeyBlock() {
        let risks = scanner.scan("-----BEGIN RSA PRIVATE KEY-----\nMIIE")
        XCTAssertTrue(risks.contains(.possiblePrivateKey))
    }

    func testDetectsEnvironmentSecretAssignment() {
        let risks = scanner.scan("OPENAI_API_KEY=secret-value-here")
        XCTAssertTrue(risks.contains(.possibleEnvironmentSecret))
    }

    func testDetectsCredentialPath() {
        let risks = scanner.scan("see .credentials.json for details")
        XCTAssertTrue(risks.contains(.credentialPath))
    }

    func testOrdinarySourceIdentifiersDoNotTrigger() {
        let text = """
            Finish the parser in ContinuityModels.swift
            Use ProviderID.claude and RankedProvider capacityHours.
            Branch continuity-mode, commit feat: add parser domain.
            """
        XCTAssertEqual(scanner.scan(text), [])
    }

    func testScansMultipleFieldsAndDedupes() {
        let session = HandoffSession(
            id: "id", provider: .claude,
            transcriptURL: URL(fileURLWithPath: "/t.jsonl"),
            projectURL: URL(fileURLWithPath: "/p", isDirectory: true),
            modifiedAt: Date(),
            latestUserText: "sk-abcdefghijklmnopqrstuvwxyz123456",
            latestAssistantText: "Bearer tokentokentoken and sk-abcdefghijklmnopqrstuvwxyz123456")
        let risks = scanner.scan(session)
        XCTAssertEqual(risks.filter { $0 == .possibleAPIKey }.count, 1)
        XCTAssertTrue(risks.contains(.possibleBearerToken))
    }

    func testRiskWarningCopyIsConservative() {
        XCTAssertEqual(
            HandoffRiskScanner.reviewWarning,
            "Review carefully; pattern checks cannot prove content is safe.")
    }
}
