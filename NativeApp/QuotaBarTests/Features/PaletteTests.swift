import XCTest
@testable import QuotaBar

/// The dashboard should look like the control panel it replaces, so the colour
/// maths is compared against the panel's own output.
final class PaletteTests: XCTestCase {

    private struct PaletteCases: Decodable {
        let brandColors: [String: String]

        enum CodingKeys: String, CodingKey {
            case brandColors = "brand_colors"
        }
    }

    private func cases() throws -> PaletteCases {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(bundle.url(forResource: "palette-cases",
                                           withExtension: "json"))
        return try JSONDecoder().decode(PaletteCases.self,
                                        from: Data(contentsOf: url))
    }

    func testZoneChangesAtWarningBoundaries() {
        XCTAssertEqual(Palette.zone(percent: 59.9, threshold: 85).hex, "#37b992")
        XCTAssertEqual(Palette.zone(percent: 60, threshold: 85).hex, "#e2a13d")
        XCTAssertEqual(Palette.zone(percent: 84.9, threshold: 85).hex, "#e2a13d")
        XCTAssertEqual(Palette.zone(percent: 85, threshold: 85).hex, "#e35d55")
        XCTAssertEqual(Palette.zone(percent: 100, threshold: 85).hex, "#e35d55")
    }

    func testZoneMovesTheRedBoundaryWithTheAlertThreshold() {
        XCTAssertEqual(Palette.zone(percent: 75, threshold: 70).hex, "#e35d55")
        XCTAssertEqual(Palette.zone(percent: 75, threshold: 80).hex, "#e2a13d")
    }

    func testStatusDotsUseTheNewSemanticColours() {
        XCTAssertEqual(Palette.statusDot(percent: 0).hex, "#37b992")
        XCTAssertEqual(Palette.statusDot(percent: 60).hex, "#e2a13d")
        XCTAssertEqual(Palette.statusDot(percent: 85).hex, "#e35d55")
        XCTAssertEqual(Palette.statusDot(percent: nil).hex, "#4a4e58",
                       "no data is grey, not green")
    }

    func testBrandColoursMatchTheControlPanel() throws {
        let expected = try cases().brandColors
        for provider in ProviderCatalog.usageSupportedIDs {
            XCTAssertEqual(ProviderStyle.brand(provider).hex,
                           expected[provider.displayName],
                           provider.displayName)
        }
    }

    func testEveryProviderHasAMarkAndAFallbackBadge() {
        for provider in ProviderID.allCases {
            XCTAssertFalse(ProviderStyle.badge(provider).isEmpty)
            XCTAssertEqual(ProviderStyle.logo(provider), provider.rawValue)
        }
    }

    /// The logos ship in the asset catalogue; without them every provider would
    /// silently fall back to initials.
    func testTheProviderLogosArePresentInTheBundle() {
        for entry in ProviderCatalog.entries where entry.logoAssetName != nil {
            let provider = entry.id
            XCTAssertNotNil(NSImage(named: ProviderStyle.logo(provider)),
                            "\(provider.displayName) logo missing from Assets")
        }
    }

    func testHexRoundTrips() {
        XCTAssertEqual(RGB(0x3B82F6).hex, "#3b82f6")
        XCTAssertEqual(RGB(0x000000).hex, "#000000")
        XCTAssertEqual(RGB(0xFFFFFF).hex, "#ffffff")
    }
}
