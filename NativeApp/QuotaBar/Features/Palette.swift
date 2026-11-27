import SwiftUI

/// A colour as components, so colours can be blended before becoming a `Color`.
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

/// Shared colours and semantic state used by the native dashboard.
enum Palette {
    // Surfaces
    static let background = RGB(0x101216)
    static let windowChrome = RGB(0x14161C)
    static let popover = RGB(0x181B23)
    static let cardFill = 0.035
    static let cardStroke = 0.07
    static let cardHoverFill = 0.055
    static let cardHoverStroke = 0.12
    static let groupFill = 0.04
    static let railFill = 0.025
    static let hairline = 0.06
    static let rowSeparator = 0.05
    static let track = 0.07

    // Text
    static let foreground = RGB(0xECEEF2)
    static let secondary = RGB(0xB6BAC2)
    static let tertiary = RGB(0x969BA6)
    static let faint = RGB(0x6A7078)
    static let bulletText = RGB(0xDFE2E8)

    // Semantics
    static let accent = RGB(0x3CC5AB)
    static let ok = RGB(0x37B992)
    static let watch = RGB(0xE2A13D)
    static let over = RGB(0xE35D55)
    static let unknown = RGB(0x4A4E58)
    static let systemBlue = RGB(0x3478F6)

    /// The solid card and hairline the Markdown reader uses.
    ///
    /// Every other surface in the app is a translucent white overlay, but the
    /// reader stacks surfaces — a code block inside a table inside a quote —
    /// and stacked translucency compounds until the nesting is unreadable.
    /// These two stay opaque for that reason, not as leftovers.
    static let card = RGB(0x1B1E26)
    static let line = RGB(0x262A33)
    static let subdued = tertiary

    /// The capacity bar's colour. `threshold` is the user's alert threshold,
    /// so the red zone begins exactly where the app has promised to warn them.
    static func zone(percent: Double, threshold: Double) -> RGB {
        if percent >= threshold { return over }
        if percent >= 60 { return watch }
        return ok
    }

    /// The status dot beside a provider. The default keeps unchanged call sites
    /// compatible until their threshold is plumbed from settings in step 2.
    static func statusDot(percent: Double?, threshold: Double = 85) -> RGB {
        guard let percent else { return unknown }
        return zone(percent: percent, threshold: threshold)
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
        case .opendesign: RGB(0x4D78CB)
        case .kimi: RGB(0x6B5CF6)
        case .kiro: RGB(0x8B5CF6)
        case .qwen: RGB(0x615CED)
        case .copilot: RGB(0x6E7681)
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
        case .opendesign: "OD"
        case .kimi: "K"
        case .kiro: "Ki"
        case .qwen: "Q"
        case .copilot: "GH"
        }
    }
}

/// A provider's mark, falling back to its initials rather than a blank square.
struct ProviderMark: View {
    let provider: ProviderID
    var size: CGFloat = 22
    var isSelected = false
    var fill: RGB?
    var cornerRadius: CGFloat?

    private var background: RGB {
        fill ?? (isSelected ? ProviderStyle.brand(provider) : Palette.line)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.3)
                .fill(background.color)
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
