import SwiftUI

/// One provider-picker used during onboarding and from the dashboard.
/// It only mutates the user's selection; discovery and refresh stay with the
/// app environment so the view never reads credentials or launches a CLI.
struct ProviderManagerView: View {
    let discoveryStates: [ProviderID: ProviderDiscoveryState]
    let enabledProviders: Set<ProviderID>
    let primaryProvider: ProviderID?
    var compact = false
    var onSetEnabled: (ProviderID, Bool) -> Void = { _, _ in }
    var onSetPrimary: (ProviderID) -> Void = { _ in }
    var onCheckAgain: () -> Void = {}
    /// Only the sheet supplies this; the onboarding page embeds the picker
    /// inline and has its own navigation, so it stays nil there.
    var onDone: (() -> Void)?

    @State private var query = ""

    private var presentation: ProviderManagerPresentation {
        ProviderManagerPresentation(
            discoveryStates: discoveryStates,
            enabledProviders: enabledProviders,
            primaryProvider: primaryProvider,
            query: query)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            if !compact { header }
            searchField
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if presentation.foundRows.isEmpty,
                       presentation.otherRows.isEmpty {
                        emptySearch
                    } else {
                        if presentation.foundRows.isEmpty {
                            Text("Install or sign in to a supported coding CLI, then choose Check again. QuotaBar never signs in or installs tools for you.")
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.tertiary.color)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel("No supported coding CLI found. QuotaBar never signs in or installs tools for you.")
                        }
                        providerSection("WE FOUND", rows: presentation.foundRows)
                        providerSection("OTHER PROVIDERS", rows: presentation.otherRows)
                    }
                }
                .padding(.trailing, 3)
            }
        }
        .padding(compact ? 0 : 22)
        // A fixed size, not a minimum: with only a minimum the sheet grew to
        // whatever the provider list needed and ran off the bottom of a small
        // screen, taking Done — the sheet's only visible way out — with it. The
        // list scrolls inside instead.
        .frame(width: compact ? nil : 560,
               height: compact ? nil : 560)
        .background(compact ? Color.clear : Palette.windowChrome.color)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Manage AI providers")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
                Text("Track only the tools you use. You can change this anytime.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.tertiary.color)
            }
            Spacer(minLength: 12)
            Button("Check again", action: onCheckAgain)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("Checks installed CLIs and local configuration again")
            if let onDone {
                // A macOS sheet has no title bar, so without this — and its
                // Escape shortcut — the picker cannot be dismissed at all.
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Done managing providers")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            TextField("Search providers", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityLabel("Search providers")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.faint.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear provider search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Color.white.opacity(Palette.groupFill),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.white.opacity(Palette.cardStroke), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func providerSection(_ title: String,
                                 rows: [ProviderManagerPresentation.Row]) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Palette.faint.color)
                .padding(.top, 3)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in providerRow(row) }
        }
    }

    private func providerRow(_ row: ProviderManagerPresentation.Row) -> some View {
        HStack(spacing: 11) {
            ProviderMark(provider: row.id, size: compact ? 28 : 32,
                         isSelected: row.isEnabled, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.entry.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.foreground.color)
                    if row.isRecommended {
                        Text("Recommended")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Palette.accent.color)
                    }
                }
                HStack(spacing: 6) {
                    Text(row.statusText)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(statusTint(row).color)
                    Text(row.detailText)
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.tertiary.color)
                        .lineLimit(compact ? 2 : 3)
                }
            }
            Spacer(minLength: 8)
            if row.isEnabled, !row.isPrimary {
                Button { onSetPrimary(row.id) } label: {
                    Image(systemName: "star")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.tertiary.color)
                .accessibilityLabel("Make \(row.entry.displayName) primary")
            }
            if row.canEnable {
                Button(row.actionTitle) {
                    onSetEnabled(row.id, !row.isEnabled)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(row.isEnabled ? Palette.over.color : Palette.accent.color)
                .accessibilityLabel("\(row.actionTitle) \(row.entry.displayName)")
            } else {
                Link(destination: row.entry.documentationURL) {
                    Text("Learn more")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Palette.systemBlue.color)
                .accessibilityLabel("Learn more about \(row.entry.displayName)")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, compact ? 7 : 10)
        .background(Color.white.opacity(row.isEnabled ? 0.055 : Palette.groupFill),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(row.isEnabled
                              ? Palette.accent.color.opacity(0.30)
                              : Color.white.opacity(Palette.hairline),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private func statusTint(_ row: ProviderManagerPresentation.Row) -> RGB {
        if row.isEnabled || row.discoveryState == .installedAndReady { return Palette.ok }
        // "Coming soon" is news, not a warning — amber would read as a fault
        // the user could fix, and there is nothing for them to do.
        if !row.canEnable { return Palette.faint }
        switch row.discoveryState {
        case .installedNeedsSetup, .detecting: return Palette.watch
        case .unavailable: return Palette.over
        case .notInstalled, .usageIntegrationUnsupported: return Palette.faint
        case .installedAndReady: return Palette.ok
        }
    }

    private var emptySearch: some View {
        VStack(spacing: 6) {
            Text("No providers match “\(query)”")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.secondary.color)
            Button("Clear search") { query = "" }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .accessibilityElement(children: .combine)
    }
}
