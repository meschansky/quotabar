import Foundation

/// The compact Overview card: where to work now, what resets next, and what
/// today's goal is not backed by.
///
/// Detailed simulation belongs on the Planner. This card exists to answer
/// "am I going to get today's work done?" in one glance, including when the
/// honest answer is "not all of it".
struct TodayPlanPresentation: Equatable, Sendable {
    let title: String
    /// "10h of 12h covered".
    let progressText: String
    /// 0…1 for the bar; 1 when the goal is fully backed.
    let progressFraction: Double
    let recommendationText: String?
    let nextResetText: String?
    /// Stated in hours rather than rounded away.
    let uncoveredText: String?
    /// Capacity that rests on a borrowed pace, named apart from the total.
    let estimatedText: String?
    /// Nil when the user chose the goal themselves.
    let goalSourceText: String?
    let isLearning: Bool
    let accessibilityLabel: String

    init(plan: DailyPlan,
         now: Date,
         locale: Locale = .current,
         timeZone: TimeZone = .current) {
        title = "Today's AI Work Plan"
        isLearning = plan.isLearning

        progressText = "\(Self.hours(plan.coveredHours)) of "
            + "\(Self.hours(plan.targetHours)) covered"
        progressFraction = plan.targetHours > 0
            ? min(1, plan.coveredHours / plan.targetHours)
            : 0

        recommendationText = plan.allocations.first.map {
            "Use \($0.provider.displayName) for the next \(Self.hours($0.hours))"
        }

        nextResetText = plan.upcomingResets.first.map {
            "\($0.provider.displayName) resets at "
                + Self.clock($0.at, locale: locale, timeZone: timeZone)
        }

        uncoveredText = plan.unmetHours > 0
            ? "About \(Self.hours(plan.unmetHours)) is not covered by "
                + "measurable capacity."
            : nil

        estimatedText = plan.estimatedOnlyHours > 0
            ? "A further \(Self.hours(plan.estimatedOnlyHours)) rests on a "
                + "borrowed pace."
            : nil

        goalSourceText = switch plan.targetSource {
        case .user: nil
        case .learned: "Goal from your typical session length"
        case .fallback: "Default goal, not yet learned"
        }

        accessibilityLabel = ([title + ".", progressText + "."]
            + [recommendationText.map { $0 + "." },
               nextResetText.map { $0 + "." },
               uncoveredText].compactMap { $0 })
            .joined(separator: " ")
    }

    /// Hours, in a card that is entirely about hours: nothing covered reads as
    /// "0h", not the "0s" a general duration formatter would produce.
    private static func hours(_ value: Double) -> String {
        value <= 0 ? "0h" : UsageCoordinator.shortDuration(value * 3_600)
    }

    private static func clock(_ date: Date,
                              locale: Locale,
                              timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }
}
