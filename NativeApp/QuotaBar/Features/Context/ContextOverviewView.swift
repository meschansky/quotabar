import AppKit
import SwiftUI

/// What your setup costs before you type, and where that cost sits.
///
/// One page with five tabs, replacing the five separate rail destinations this
/// used to need. The Instructions tab keeps the full Markdown reader rather
/// than the row-only list the prototype sketched — that reader is a shipped
/// feature, not decoration.
struct ContextOverviewView: View {
    let presentation: ContextPresentation
    var initialTab: ContextTab = .largest

    @State private var tab: ContextTab

    init(presentation: ContextPresentation, initialTab: ContextTab = .largest) {
        self.presentation = presentation
        self.initialTab = initialTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            statCards
            tabStrip
            content
            footnote
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.background.color)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Context")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 12)
            Text("Estimated from file sizes · measured when the CLI reports it")
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
        }
    }

    // MARK: - Stat cards

    private var statCards: some View {
        HStack(alignment: .top, spacing: 14) {
            statCard(label: presentation.firstCardLabel,
                     value: presentation.alwaysTokensText)
            statCard(label: "Only if invoked",
                     value: presentation.onInvokeTokensText)
            // Absent without evidence: nothing may be called unused on the
            // strength of a record that was never kept.
            if let count = presentation.unusedServersCountText {
                statCard(label: "Unused MCP servers", value: count,
                         suffix: "in 30 days", tint: Palette.watch)
            }
        }
    }

    private func statCard(label: String, value: String, suffix: String? = nil,
                          tint: RGB? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle((tint ?? Palette.faint).color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 24, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle((tint ?? Palette.foreground).color)
                if let suffix {
                    Text(suffix)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle((tint ?? Palette.tertiary).color
                            .opacity(0.7))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(tint.map { $0.color.opacity(0.08) }
                    ?? Color.white.opacity(Palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(tint.map { $0.color.opacity(0.25) }
                              ?? Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value) \(suffix ?? "")")
    }

    // MARK: - Tabs

    private var tabStrip: some View {
        HStack(spacing: 4) {
            ForEach(ContextTab.allCases) { option in
                let isSelected = tab == option
                Button { tab = option } label: {
                    Text(option.label)
                        .font(.system(size: 12,
                                      weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected
                                         ? Palette.foreground.color
                                         : Palette.tertiary.color)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 13)
                        .background(isSelected
                                    ? Color.white.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(option.label)")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var content: some View {
        if tab == .instructions {
            InstructionsView(presentation: presentation)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                      lineWidth: 1)
                }
        } else {
            rowList
        }
    }

    private var rowList: some View {
        let rows = presentation.tabRows(for: tab)
        return Group {
            if rows.isEmpty {
                DashboardCard {
                    Text("Nothing of this kind is configured.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) {
                            index, row in
                            ContextRowView(row: row)
                            if index < rows.count - 1 {
                                Rectangle()
                                    .fill(Color.white
                                        .opacity(Palette.rowSeparator))
                                    .frame(height: 1)
                            }
                        }
                    }
                }
                .background(Color.white.opacity(Palette.cardFill),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                      lineWidth: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var footnote: some View {
        Text("Nothing is called unused without evidence — enable session-log "
             + "scanning in Settings → Context.")
            .font(.system(size: 11))
            .foregroundStyle(Palette.faint.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One line in any context list.
///
/// Double-clicking or using the context menu opens the file in whichever app
/// Launch Services already associates with it. The handler is resolved once
/// in `.task`, never in `body` — this view re-renders on every usage tick,
/// and a computed property would fire a synchronous Launch Services call per
/// row per tick.
struct ContextRowView: View {
    let row: ContextPresentation.TabRow

    @State private var handler: URL?

    private var item: ContextItem { row.row.item }

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: item.path.path)
    }

    /// All `.mcpServer` rows share one config path, so the label names that
    /// file rather than repeating the same app name on every row.
    private var sharedConfigName: String? {
        guard item.kind == .mcpServer else { return nil }
        return (item.path.path as NSString).abbreviatingWithTildeInPath
    }

    private var openTitle: String {
        FileOpener.openTitle(handler: handler, fileExists: fileExists,
                             sharedConfigName: sharedConfigName)
    }

    var body: some View {
        HStack(spacing: 11) {
            ProviderMark(provider: item.cli, size: 20, isSelected: true,
                         cornerRadius: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            costBar
            Text(row.row.costText)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary.color)
                .frame(width: 80, alignment: .trailing)
            Text(row.row.lastUsedText ?? "—")
                .font(.system(size: 10.5))
                .foregroundStyle(lastUsedTint.color)
                .frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 16)
        // Never the whole row as a Button: a stray click that yanks focus out
        // of a menu-bar popover is the worst outcome available here.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { openIfPossible() }
        .contextMenu {
            Button(openTitle) { openIfPossible() }
                .disabled(!FileOpener.canOpen(handler: handler))
            Button("Reveal in Finder") { FileOpener.reveal(item.path) }
            Button("Copy Path") { copyToPasteboard(item.path.path) }
        }
        .help(openTitle)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text(openTitle)) { openIfPossible() }
        .task { handler = FileOpener.handler(for: item.path) }
    }

    /// Nothing is drawn when the cost cannot be measured: a zero-length bar
    /// would read as "free" rather than "unknown".
    private var costBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(Palette.track))
                if row.barFraction > 0 {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Palette.accent.color.opacity(0.6))
                        .frame(width: geometry.size.width
                               * CGFloat(min(max(row.barFraction, 0), 1)))
                }
            }
        }
        .frame(width: 130, height: 5)
        .accessibilityHidden(true)
    }

    /// Amber past the point where the app is willing to call something unused.
    private var lastUsedTint: RGB {
        guard let text = row.row.lastUsedText,
              let days = Int(text.prefix { $0.isNumber }), text.hasSuffix("d ago")
        else { return Palette.faint }
        return days >= 30 ? Palette.watch : Palette.faint
    }

    private func openIfPossible() {
        guard FileOpener.canOpen(handler: handler) else { return }
        FileOpener.open(item.path)
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
