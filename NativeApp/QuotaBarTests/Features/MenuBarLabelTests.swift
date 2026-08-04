import SwiftUI
import XCTest
@testable import QuotaBar

/// A `MenuBarExtra` label is rasterised into the status item's button, which
/// takes only `Text` and `Image` — handing it drawn shapes silently produced an
/// empty status item. These tests render the real image and prove it has ink.
@MainActor
final class MenuBarLabelTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func item(_ percent: Double?,
                      mode: MenuBarDisplayMode) -> MenuBarPresentation.MenuBarItem {
        let snapshots: [UsageSnapshot] = percent.map { value in
            [UsageSnapshot(
                provider: .claude,
                windows: [UsageWindow(label: "5h", usedPercent: value,
                                      resetsAt: now.addingTimeInterval(3_600),
                                      approximate: false)],
                status: .ok, detail: "", fetchedAt: now)]
        } ?? []
        return MenuBarPresentation(snapshots: snapshots, now: now)
            .menuBarItem(mode: mode)
    }

    /// Counts pixels the label actually painted. Zero means the status item
    /// would show nothing at all.
    private func inkedPixels(_ image: NSImage) throws -> Int {
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        var inked = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where
                (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.01 {
                inked += 1
            }
        }
        return inked
    }

    func testEveryDisplayModeRendersAVisibleStatusItem() throws {
        for mode in MenuBarDisplayMode.allCases {
            let image = MenuBarLabel.image(for: item(89, mode: mode))
            XCTAssertGreaterThan(image.size.width, 0, "\(mode) had no width")
            XCTAssertGreaterThan(image.size.height, 0, "\(mode) had no height")
            XCTAssertGreaterThan(try inkedPixels(image), 0,
                                 "\(mode) rendered a blank status item")
        }
    }

    func testTheNoDataStateStillDrawsSomething() throws {
        let image = MenuBarLabel.image(for: item(nil, mode: .iconAndPercent))
        XCTAssertGreaterThan(try inkedPixels(image), 0)
    }

    /// Colour survives only where it means something; elsewhere the template
    /// flag lets macOS pick a colour that contrasts with the menu bar.
    func testTemplateRenderingFollowsTheSemanticColourDecision() {
        XCTAssertTrue(MenuBarLabel.image(for: item(41, mode: .iconAndPercent))
            .isTemplate)
        XCTAssertFalse(MenuBarLabel.image(for: item(90, mode: .iconAndPercent))
            .isTemplate)
    }
}
