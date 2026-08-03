import SwiftUI

/// A colour as components, so segments can be blended before becoming a `Color`.
struct RGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ hex: UInt32) {
        red = Double((hex >> 16) & 0xFF)
        green = Double((hex >> 8) & 0xFF)
        blue = Double(hex & 0xFF)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Mixes `self` into `other` by `amount`, matching the reference panel's
    /// `blend()` including its rounding.
    func blended(into other: RGB, amount: Double) -> RGB {
        func mix(_ a: Double, _ b: Double) -> Double {
            // Python's round() breaks ties to even; matching it keeps the
            // blended segment byte-identical to the reference panel's.
            Statistics.roundHalfToEven(a * amount + b * (1 - amount))
        }
        return RGB(red: mix(red, other.red), green: mix(green, other.green),
                   blue: mix(blue, other.blue))
    }

    var color: Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255)
    }

    var hex: String {
        String(format: "#%02x%02x%02x", Int(red), Int(green), Int(blue))
    }
}

/// The control panel's palette, carried over so the native app looks like the
/// tool it replaces rather than a default SwiftUI form.
enum Palette {
    static let background = RGB(0x14161C)
    static let railBackground = RGB(0x181B23)
    static let card = RGB(0x1B1E26)
    static let line = RGB(0x262A33)
    static let foreground = RGB(0xECEEF2)
    static let subdued = RGB(0x8B8F99)
    static let accent = RGB(0x35C4A8)
    static let track = RGB(0x262931)

    static let ok = RGB(0x4CD964)
    static let watch = RGB(0xFFB340)
    static let over = RGB(0xE8483F)
    static let unknown = RGB(0x4A4E58)

    static let dangerThreshold = 85.0
    static let segmentCount = 16

    /// Cool to warm, one entry per segment: position alone tells you the zone.
    static let ramp: [RGB] = [
        RGB(0x3B82F6), RGB(0x3B82F6), RGB(0x38A8E8), RGB(0x38A8E8),
        RGB(0x35C4A8), RGB(0x35C4A8), RGB(0x4FC47F), RGB(0x4FC47F),
        RGB(0xF5C242), RGB(0xF5C242), RGB(0xF0913A), RGB(0xF0913A),
        RGB(0xE8613C), RGB(0xE8613C), RGB(0xE8483F), RGB(0xE8483F),
    ]

    /// Row accents for list bullets, same family as the ramp.
    static let dots: [RGB] = [
        RGB(0x35C4A8), RGB(0x3AA9C9), RGB(0x3B82F6),
        RGB(0x4FC47F), RGB(0xF5C242), RGB(0xF0913A),
    ]

    /// Fill colours for the gauge's segments; the partly-filled one is dimmed
    /// towards the track rather than snapping on.
    static func gaugeSegments(percent: Double) -> [RGB] {
        let filled = min(max(percent, 0), 100) / 100 * Double(segmentCount)
        return (0..<segmentCount).map { index in
            let position = Double(index)
            if position + 1 <= filled { return ramp[index] }
            if position < filled {
                return ramp[index].blended(into: track, amount: filled - position)
            }
            return track
        }
    }

    /// The status dot beside a provider: green, amber, red — or grey for
    /// "nothing to say yet", which is not the same as zero.
    static func statusDot(percent: Double?) -> RGB {
        guard let percent else { return unknown }
        if percent < 60 { return ok }
        return percent < dangerThreshold ? watch : over
    }
}

/// Each provider's own mark and brand colour.
///
/// The logos are the vendors' trademarks, used only to identify their product
/// in this dashboard.
enum ProviderStyle {
    static func brand(_ provider: ProviderID) -> RGB {
        switch provider {
        case .claude: RGB(0xD97757)
        case .codex: RGB(0x10A37F)
        case .grok: RGB(0x63636D)
        case .gemini: RGB(0x4C8DF6)
        }
    }

    /// Asset-catalogue name of the vendor mark.
    static func logo(_ provider: ProviderID) -> String { provider.rawValue }

    /// Shown when the logo asset is unavailable.
    static func badge(_ provider: ProviderID) -> String {
        switch provider {
        case .claude: "C"
        case .codex: "X"
        case .grok: "Gr"
        case .gemini: "Ge"
        }
    }
}

/// A provider's mark, falling back to its initials rather than a blank square.
struct ProviderMark: View {
    let provider: ProviderID
    var size: CGFloat = 22
    var isSelected = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(isSelected
                      ? ProviderStyle.brand(provider).color
                      : Palette.line.color)
            if let image = NSImage(named: ProviderStyle.logo(provider)) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.62, height: size * 0.62)
                    .foregroundStyle(.white)
            } else {
                Text(ProviderStyle.badge(provider))
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
