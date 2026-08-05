import XCTest
@testable import QuotaBar

/// The settings window's panes, its editable plan fields and the strings it
/// puts beside each provider.
final class SettingsPresentationTests: XCTestCase {

    // MARK: - Panes

    func testThePanesMatchThePrototypeInOrder() {
        XCTAssertEqual(SettingsPane.allCases.map(\.title),
                       ["General", "Alerts", "Providers", "Context",
                        "Activity", "Continuity", "Updates"])
        XCTAssertEqual(SettingsPane.allCases.map(\.glyph),
                       ["⚙", "!", "◇", "{}", "≋", "⇄", "↻"])
        XCTAssertEqual(SettingsPane.default, .general)
        XCTAssertEqual(SettingsPane.continuity.title, "Continuity")
        XCTAssertEqual(SettingsPane.continuity.tileColour, RGB(0x2F9E8F))
    }

    func testEachPaneTileHasItsOwnColour() {
        XCTAssertEqual(Set(SettingsPane.allCases.map(\.tileColour.hex)).count,
                       SettingsPane.allCases.count)
        XCTAssertEqual(SettingsPane.alerts.tileColour, Palette.over)
        XCTAssertEqual(SettingsPane.updates.tileColour, Palette.ok)
    }

    // MARK: - Alert threshold

    /// 50–95 in fives. 100 was offered before, which promised a warning that
    /// could only arrive once the window was already spent.
    func testTheThresholdSliderStopsShortOfAHundred() {
        XCTAssertEqual(SettingsStore.alertThresholdRange, 50...95)
        XCTAssertEqual(SettingsStore.alertThresholdStep, 5)
    }

    // MARK: - Plan price editing

    func testAPriceIsParsedFromWhatTheUserTyped() {
        XCTAssertEqual(PlanEditing.price(from: "100"), Decimal(100))
        XCTAssertEqual(PlanEditing.price(from: "20.50"), Decimal(string: "20.50"))
        XCTAssertEqual(PlanEditing.price(from: " 30 "), Decimal(30))
        XCTAssertEqual(PlanEditing.price(from: "$100.00"), Decimal(100))
    }

    /// Rejected rather than silently stored as zero: a wrong price produces a
    /// wrong verdict about real money.
    func testNonNumericInputIsRejectedRatherThanStoredAsZero() {
        XCTAssertNil(PlanEditing.price(from: "free"))
        XCTAssertNil(PlanEditing.price(from: ""))
        XCTAssertNil(PlanEditing.price(from: "   "))
        XCTAssertNil(PlanEditing.price(from: "-20"))
    }

    func testAnEmptyFieldClearsThePriceInsteadOfKeepingTheOldOne() {
        var plan: SubscriptionPlan? = SubscriptionPlan(name: "Max 5×",
                                                       monthlyCost: 100,
                                                       currency: "USD")
        plan = PlanEditing.updating(plan, priceText: "")
        XCTAssertNil(plan?.monthlyCost)
        XCTAssertEqual(plan?.name, "Max 5×", "clearing a price keeps the plan")
    }

    func testEditingThePlanNameKeepsThePrice() {
        let plan = PlanEditing.updating(
            SubscriptionPlan(name: "Plus", monthlyCost: 20, currency: "USD"),
            planName: "Pro")
        XCTAssertEqual(plan?.name, "Pro")
        XCTAssertEqual(plan?.monthlyCost, Decimal(20))
    }

    func testAnUnknownPriceRoundTripsAsAnEmptyField() {
        XCTAssertEqual(PlanEditing.priceText(nil), "")
        XCTAssertEqual(PlanEditing.priceText(Decimal(100)), "100")
    }

    // MARK: - Provider state strings

    func testAConnectedProviderSaysHowItsNumberIsObtained() {
        XCTAssertEqual(ProviderConnectionLabel.text(.claude, state: .connected),
                       "Connected · measured")
        XCTAssertEqual(ProviderConnectionLabel.text(.grok, state: .connected),
                       "Connected · from logs")
        XCTAssertEqual(ProviderConnectionLabel.text(.gemini, state: .connected),
                       "Connected · estimated")
    }

    /// An estimate is amber even when the CLI is perfectly reachable — the
    /// caution is about the number, not the connection.
    func testAnEstimatedProviderIsAmberEvenWhenConnected() {
        XCTAssertEqual(ProviderConnectionLabel.tint(.claude, state: .connected),
                       Palette.ok)
        XCTAssertEqual(ProviderConnectionLabel.tint(.gemini, state: .connected),
                       Palette.watch)
    }

    func testEveryFailureStateNamesItself() {
        XCTAssertEqual(
            ProviderConnectionLabel.text(.claude, state: .needsLogin("x")),
            "Needs login")
        XCTAssertEqual(ProviderConnectionLabel.text(.codex, state: .notInstalled),
                       "Not installed")
        XCTAssertEqual(
            ProviderConnectionLabel.text(.grok, state: .unavailable("x")),
            "Unavailable")
        XCTAssertEqual(ProviderConnectionLabel.tint(.codex, state: .notInstalled),
                       Palette.tertiary)
    }

    func testAnUndetectedProviderSaysItIsStillChecking() {
        XCTAssertEqual(ProviderConnectionLabel.text(.claude, state: nil),
                       "Checking…")
    }

    // MARK: - Updates

    func testTheVersionRowReadsTheRunningBuild() {
        XCTAssertEqual(
            AppIdentity.versionText(shortVersion: "1.0.0", build: "214"),
            "Version 1.0.0 (214)")
        XCTAssertEqual(AppIdentity.versionText(shortVersion: "1.0.0", build: nil),
                       "Version 1.0.0")
        XCTAssertEqual(AppIdentity.versionText(shortVersion: nil, build: nil),
                       "Version unknown")
    }

    func testTheUpdateStatusSaysWhenItIsChecking() {
        XCTAssertEqual(UpdateStatusText.checking.text, "Checking…")
        XCTAssertEqual(UpdateStatusText.idle.text, "Up to date")
        XCTAssertEqual(UpdateStatusText.idle.tint, Palette.ok)
        XCTAssertEqual(UpdateStatusText.checking.tint, Palette.tertiary)
    }
}
