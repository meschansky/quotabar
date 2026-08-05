import SwiftUI

/// Where a provider's quota went, as QuotaBar locally estimates it.
///
/// Every number arrives already computed in `ActivityBreakdownPresentation`;
/// this file lays out bars and text. It sits below History because History
/// answers *when* usage changed and this answers *why QuotaBar thinks it did*.
struct ActivityBreakdownView: View {
    let presentation: ActivityBreakdownPresentation
    var onEnable: () -> Void = {}
    var onSelectWindow: (String) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 14) {
                header
                contentForState
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.title)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(presentation.title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if presentation.windowOptions.count > 1 {
                    windowPicker
                }
            }
            Text(presentation.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(Palette.tertiary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Plain buttons rather than a Picker so every option is individually
    /// keyboard reachable and announces its own selected state.
    private var windowPicker: some View {
        HStack(spacing: 3) {
            ForEach(presentation.windowOptions) { option in
                let isSelected = option.label == presentation.selectedLabel
                Button { onSelectWindow(option.label) } label: {
                    Text(option.label)
                        .font(.system(size: 11,
                                      weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected
                                         ? Palette.foreground.color
                                         : Palette.tertiary.color)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 10)
                        .background(isSelected
                                    ? Color.white.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Activity window: \(option.title)")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
    }

    // MARK: - States

    @ViewBuilder
    private var contentForState: some View {
        switch presentation.state {
        case .disabled:
            consent
        case .scanning, .noUsage:
            note
        case .data, .unsupported, .failed:
            VStack(alignment: .leading, spacing: 12) {
                totalRow
                stackedBar
                categoryRows
                note
            }
        }
    }

    private var consent: some View {
        VStack(alignment: .leading, spacing: 10) {
            note
            if let actionTitle = presentation.actionTitle {
                Button(actionTitle, action: onEnable)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel(actionTitle)
            }
        }
    }

    private var note: some View {
        Text(presentation.noteText)
            .font(.system(size: 11))
            .foregroundStyle(Palette.tertiary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var totalRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(presentation.totalText ?? "")
                .font(.system(size: 18, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Palette.foreground.color)
                .accessibilityLabel(presentation.totalAccessibilityLabel
                                    ?? presentation.totalText ?? "")
            Spacer(minLength: 8)
            ForEach([presentation.coverageText, presentation.segmentCountText]
                .compactMap { $0 }, id: \.self) { text in
                Text(text)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint.color)
            }
        }
    }

    /// The one place a proportional width is needed. Bar length is share of the
    /// selected provider total, not a second 0–100 quota scale.
    private var stackedBar: some View {
        GeometryReader { proxy in
            HStack(spacing: 1) {
                ForEach(presentation.rows.filter { $0.share > 0 }) { row in
                    Rectangle()
                        .fill(row.tint.color)
                        .frame(width: max(1, proxy.size.width * row.share))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .frame(height: 10)
        .background(Color.white.opacity(Palette.track),
                    in: RoundedRectangle(cornerRadius: 4))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2),
                   value: presentation.rows)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.sumCheckAccessibilityLabel
                            ?? presentation.title)
    }

    private var categoryRows: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(presentation.rows) { row in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(row.tint.color)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(row.title)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.bulletText.color)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(row.shareText)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Palette.faint.color)
                    Text(row.percentText)
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.foreground.color)
                        .frame(width: 46, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibilityLabel)
            }
        }
    }
}
