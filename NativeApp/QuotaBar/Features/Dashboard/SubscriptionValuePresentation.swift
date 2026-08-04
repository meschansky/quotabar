import Foundation

/// The coaching card above the subscriptions table: what the stack costs, what
/// is confidently recoverable, and why.
struct SubscriptionValuePresentation: Equatable, Sendable {

    struct Row: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let name: String
        let actionChip: String
        let actionTint: RGB
        let actionSentence: String
        let confidenceChip: String
        let confidenceTint: RGB
        let evidence: [String]
        /// "renews in 12d", only when configured and still ahead.
        let renewalText: String?
        /// Stated for a cancellation only.
        let savingText: String?
        /// The exact periods and thresholds behind the verdict.
        let whyLines: [String]
        let accessibilityLabel: String

        var id: ProviderID { provider }
    }

    let totalText: String?
    let recoverableText: String?
    let annualText: String?
    let learningText: String?
    /// Shown when no plan has a price at all.
    let priceHint: String?
    /// Shown instead of a total when currencies disagree.
    let mixedCurrencyNote: String?
    let rows: [Row]
    let footnote: String

    init(summary: SubscriptionValueSummary,
         localCurrency: String = Locale.current.currency?.identifier ?? "USD") {

        let priced = summary.assessments.compactMap(\.monthlyCost)
        let currencies = Set(summary.assessments.compactMap {
            $0.monthlyCost == nil ? nil : ($0.currency ?? localCurrency)
        })

        totalText = summary.totalMonthly.map {
            SubscriptionReportPresentation.money($0,
                                                 currency: summary.currency
                                                     ?? localCurrency)
        }
        recoverableText = summary.recoverableMonthly.map {
            SubscriptionReportPresentation.money($0, currency: summary.currency
                                                 ?? localCurrency)
        }
        annualText = summary.potentialAnnual.map {
            SubscriptionReportPresentation.money($0, currency: summary.currency
                                                 ?? localCurrency)
        }
        learningText = summary.learningCount > 0
            ? "\(summary.learningCount) still learning"
            : nil
        priceHint = priced.isEmpty
            ? "Add your plan prices in Settings to see what each one costs you."
            : nil
        mixedCurrencyNote = currencies.count > 1
            ? "Plans are priced in more than one currency, so QuotaBar does not "
                + "add them up."
            : nil

        rows = summary.assessments.map {
            Self.row($0, localCurrency: localCurrency)
        }
        footnote = "Verdicts use completed billing periods only. QuotaBar never "
            + "cancels anything for you."
    }

    private static func row(_ assessment: SubscriptionValueAssessment,
                            localCurrency: String) -> Row {
        var saving: String?
        if let monthly = assessment.monthlyRecoverable {
            let currency = assessment.currency ?? localCurrency
            let monthlyText = SubscriptionReportPresentation.money(
                monthly, currency: currency)
            if let annual = assessment.potentialAnnualSaving {
                let annualText = SubscriptionReportPresentation.money(
                    annual, currency: currency)
                saving = "Saves \(monthlyText)/mo · \(annualText)/yr potential"
            } else {
                saving = "Saves \(monthlyText)/mo"
            }
        }

        var why = assessment.evidence
        if let limitation = assessment.limitation { why.append(limitation) }

        return Row(
            provider: assessment.provider,
            name: assessment.provider.displayName,
            actionChip: assessment.action.chip,
            actionTint: tint(assessment.action),
            actionSentence: assessment.action.sentence,
            confidenceChip: assessment.confidence.label,
            confidenceTint: tint(assessment.confidence),
            evidence: assessment.evidence,
            renewalText: assessment.renewalText,
            savingText: saving,
            whyLines: why,
            accessibilityLabel: accessibilityLabel(assessment,
                                                   localCurrency: localCurrency))
    }

    private static func accessibilityLabel(
        _ assessment: SubscriptionValueAssessment,
        localCurrency: String
    ) -> String {
        var parts = [assessment.provider.displayName,
                     assessment.action.sentence.lowercased(),
                     assessment.confidence.label.lowercased(),
                     "\(assessment.completedPeriods) completed "
                        + "\(assessment.completedPeriods == 1 ? "period" : "periods")"]
        if let monthly = assessment.monthlyRecoverable {
            let money = SubscriptionReportPresentation.money(
                monthly, currency: assessment.currency ?? localCurrency)
            parts.append("saves \(money) per month")
        }
        if let renewal = assessment.renewalText { parts.append(renewal) }
        return parts.joined(separator: ", ") + "."
    }

    private static func tint(_ action: ValueAction) -> RGB {
        switch action {
        case .keep: Palette.ok
        case .review: Palette.watch
        case .considerCancelling: Palette.over
        case .needsData: Palette.tertiary
        }
    }

    private static func tint(_ confidence: EvidenceConfidence) -> RGB {
        switch confidence {
        case .high, .medium: Palette.tertiary
        case .low: Palette.watch
        case .learning: Palette.faint
        }
    }
}
