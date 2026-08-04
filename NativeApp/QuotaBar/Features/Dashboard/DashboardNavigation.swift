import Foundation

/// Which dashboard page is showing.
///
/// Deliberately not nested inside `DashboardView`: the launch page and the
/// shape of the rail are part of the app's contract, and keeping the enum at
/// file scope lets them be asserted without a running app.
///
/// The four standalone context entries the rail used to carry — Skills,
/// Plugins, MCP servers, Instructions — are tabs inside the Context page now,
/// so there is exactly one context destination here.
enum DashboardSelection: Hashable, Sendable {
    case overview
    /// "Can I finish this?" — a doing destination, so it sits beside Overview
    /// rather than under Insights.
    case planner
    /// Local handoff preview between coding CLIs when capacity is tight.
    case continuity
    case provider(ProviderID)
    case report
    case context

    /// Opening on a provider meant the dashboard answered "how is Claude?"
    /// before the user had asked. Overview answers "where should I work?".
    static let `default` = DashboardSelection.overview

    /// Documented rail order for product and tests.
    static let railOrderLabels = [
        "Overview", "Planner", "Continuity", "Providers", "Subscriptions", "Context",
    ]
}
