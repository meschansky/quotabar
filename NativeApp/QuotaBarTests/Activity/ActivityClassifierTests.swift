import XCTest
@testable import QuotaBar

final class ActivityClassifierTests: XCTestCase {
    private let classifier = ActivityClassifier()

    func testStableDisplayOrderContainsEveryCategoryOnce() {
        XCTAssertEqual(ActivityCategory.displayOrder,
            [.buildEdit, .debugTest, .planDesign, .reviewExplain,
             .researchExplore, .unclassified])
    }

    func testClearPurposesClassifyWithoutReadingAssistantText() {
        XCTAssertEqual(classifier.classify(
            userText: "Implement the settings screen and update the tests",
            toolNames: ["Read", "Edit", "Write"]).category, .buildEdit)
        XCTAssertEqual(classifier.classify(
            userText: "Find why this XCTest crashes and fix the failure",
            toolNames: ["Read", "Bash", "Edit"]).category, .debugTest)
        XCTAssertEqual(classifier.classify(
            userText: "Design the persistence architecture and write a plan",
            toolNames: ["Read"]).category, .planDesign)
        XCTAssertEqual(classifier.classify(
            userText: "Review this pull request and explain the risks",
            toolNames: ["Read", "Grep"]).category, .reviewExplain)
        XCTAssertEqual(classifier.classify(
            userText: "Research the official documentation and compare options",
            toolNames: ["WebSearch", "WebFetch"]).category, .researchExplore)
    }

    func testDominanceAndAmbiguityStayHonest() {
        XCTAssertEqual(classifier.classify(
            userText: "Fix the failing test in the feature I just built",
            toolNames: ["Edit", "Bash"]).category, .debugTest)
        XCTAssertEqual(classifier.classify(
            userText: "Research this, design three options, implement one, and review it",
            toolNames: []).category, .unclassified)
        XCTAssertEqual(classifier.classify(userText: "hello", toolNames: []).category,
                       .unclassified)
    }

    func testToolNamesCannotOverrideAnUnclearIntentByThemselves() {
        let result = classifier.classify(userText: "continue", toolNames: ["Edit"])
        XCTAssertEqual(result.category, .unclassified)
        XCTAssertEqual(result.confidence, .unclassified)
    }

    /// Measured against real local sessions, the first lexicon left roughly
    /// three quarters of genuine turns Unclassified: people report a symptom
    /// ("the button is not showing") far more often than they name a discipline
    /// ("debug"). These are the everyday phrasings that were being missed.
    func testEverydayPhrasingsAreClassifiedNotDroppedAsUnclear() {
        let cases: [(String, ActivityCategory)] = [
            ("the done button is not showing and i am stuck here", .debugTest),
            ("this is broken after the last change", .debugTest),
            ("the tests are failing on CI", .debugTest),
            ("add a delete action to the settings pane", .buildEdit),
            ("make the card wider and rename that property", .buildEdit),
            ("please update the icon everywhere it appears", .buildEdit),
            ("should we use a queue or a lock here", .planDesign),
            ("what is the best way to structure this feature", .planDesign),
            ("how does the incremental reader decide what to skip", .reviewExplain),
            ("walk me through what this function returns", .reviewExplain),
            ("what are the options for storing this locally", .researchExplore),
            ("is there a way to do this without a new dependency", .researchExplore),
        ]

        for (text, expected) in cases {
            XCTAssertEqual(classifier.classify(userText: text, toolNames: []).category,
                           expected, "misread: \"\(text)\"")
        }
    }

    /// Widening the lexicon must not make the classifier over-confident: a turn
    /// with two equally strong purposes, and a turn with none, both stay
    /// Unclassified.
    func testAWiderLexiconStillRefusesToGuess() {
        for text in [
            "Research this, design three options, implement one, and review it",
            "ok",
            "yes please go ahead",
            "thanks, that looks right",
        ] {
            XCTAssertEqual(classifier.classify(userText: text, toolNames: []).category,
                           .unclassified, "over-read: \"\(text)\"")
        }
    }
}
