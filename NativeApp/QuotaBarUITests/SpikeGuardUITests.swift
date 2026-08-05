import XCTest

/// Drives the synthetic Spike Guard fixture end to end: the card is on the
/// provider page above History, its actions are reachable, and the project list
/// appears only after the user asks for it.
///
/// Elements are found by accessibility identifier and then *read*, rather than
/// looked up by their text. SwiftUI hands a container's identifier down to its
/// children, so every text inside the card answers to `spike-guard-card` and to
/// nothing else unless it carries an identifier of its own — which the title,
/// the summary and each project row now do.
@MainActor
final class SpikeGuardUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Reached through onboarding rather than the status item, for the same
    /// reason as the Activity fixture: a full menu bar can leave the status item
    /// unhittable, which says nothing about the card.
    private func openClaudePage() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", "spikeGuard", "-showOnboarding"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Private by design"]
            .waitForExistence(timeout: 20))
        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Choose your AI providers"]
            .waitForExistence(timeout: 20))
        app.buttons["Continue"].click()
        let open = app.buttons["Open Dashboard"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.click()

        let claude = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Claude")).firstMatch
        XCTAssertTrue(claude.waitForExistence(timeout: 20))
        claude.click()
        return app
    }

    func testTheActiveCardSitsAboveHistoryAndStatesThePace() {
        let app = openClaudePage()

        let title = app.staticTexts["spike-guard-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertEqual(title.label, "Claude usage spike")

        let summary = app.staticTexts["spike-guard-summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertTrue(summary.label.contains("x your usual pace"), summary.label)

        let history = app.staticTexts["History"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertLessThan(title.frame.minY, history.frame.minY,
                          "the spike card must sit above History")
    }

    func testEveryActionIsReachableAndProjectsAreOptIn() {
        let app = openClaudePage()

        XCTAssertTrue(app.staticTexts["spike-guard-title"].firstMatch
            .waitForExistence(timeout: 20))

        let projects = app.descendants(matching: .any)
            .matching(identifier: "spike-guard-project")
        XCTAssertEqual(projects.count, 0,
                       "the fixture's projects are behind the expansion")

        let inspect = app.buttons["spike-guard-inspect"].firstMatch
        XCTAssertTrue(inspect.waitForExistence(timeout: 10))
        inspect.click()

        XCTAssertTrue(projects.firstMatch.waitForExistence(timeout: 10))
        let rows = projects.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(rows.count, 2, rows.joined(separator: " | "))
        XCTAssertTrue(rows.contains { $0.hasPrefix("RepWiser") }, rows.description)
        XCTAssertTrue(rows.contains { $0.hasPrefix("SchemaStruct") },
                      rows.description)
        XCTAssertTrue(rows.contains { $0.contains("likely major contributor") },
                      rows.description)
        for row in rows {
            XCTAssertFalse(row.contains("%"),
                           "a project row may never claim a share of the quota")
        }

        for identifier in ["spike-guard-expected", "spike-guard-remind",
                           "spike-guard-silence", "spike-guard-copy"] {
            let button = app.buttons[identifier].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), identifier)
            XCTAssertTrue(button.isHittable, identifier)
        }

        // Answering the spike is accepted and leaves the card readable.
        app.buttons["spike-guard-expected"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["spike-guard-title"].firstMatch.exists)
    }
}
