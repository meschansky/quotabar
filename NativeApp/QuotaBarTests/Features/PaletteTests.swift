import XCTest
@testable import QuotaBar

/// The dashboard should look like the control panel it replaces, so the colour
/// maths is compared against the panel's own output.
final class PaletteTests: XCTestCase {

    private struct PaletteCases: Decodable {
        struct Segments: Decodable { let percent: Double; let expected: [String] }
        struct Dot: Decodable { let percent: Double; let expected: String }
        let segments: [Segments]
        let dots: [Dot]
        let dotUnknown: String
        let brandColors: [String: String]

        enum CodingKeys: String, CodingKey {
            case segments, dots
            case dotUnknown = "dot_unknown"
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

    func testGaugeSegmentsMatchTheControlPanel() throws {
        for testCase in try cases().segments {
            let got = Palette.gaugeSegments(percent: testCase.percent).map(\.hex)
            XCTAssertEqual(got, testCase.expected, "at \(testCase.percent)%")
        }
    }

    func testTheGaugeAlwaysHasSixteenSegments() {
        for percent in [-10.0, 0, 37.5, 100, 250] {
            XCTAssertEqual(Palette.gaugeSegments(percent: percent).count, 16)
        }
    }

    func testAnEmptyGaugeIsAllTrackAndAFullOneIsAllRamp() {
        XCTAssertEqual(Set(Palette.gaugeSegments(percent: 0).map(\.hex)),
                       [Palette.track.hex])
        XCTAssertEqual(Palette.gaugeSegments(percent: 100).map(\.hex),
                       Palette.ramp.map(\.hex))
    }

    /// A partly-filled segment is dimmed towards the track rather than snapping
    /// on, which is what makes small percentages readable at all.
    func testThePartlyFilledSegmentIsBlended() {
        let segments = Palette.gaugeSegments(percent: 0.1)
        XCTAssertNotEqual(segments[0].hex, Palette.track.hex)
        XCTAssertNotEqual(segments[0].hex, Palette.ramp[0].hex)
        XCTAssertEqual(segments[1].hex, Palette.track.hex)
    }

    func testStatusDotsMatchTheControlPanel() throws {
        let cases = try cases()
        for testCase in cases.dots {
            XCTAssertEqual(Palette.statusDot(percent: testCase.percent).hex,
                           testCase.expected, "at \(testCase.percent)%")
        }
        XCTAssertEqual(Palette.statusDot(percent: nil).hex, cases.dotUnknown,
                       "no data is grey, not green")
    }

    func testBrandColoursMatchTheControlPanel() throws {
        let expected = try cases().brandColors
        for provider in ProviderID.allCases {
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
        for provider in ProviderID.allCases {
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
