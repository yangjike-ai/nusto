// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// A single real quota period. Keeping the period label attached to its
/// value prevents callers from accidentally treating a weekly-only value as
/// both the short and long window.
struct QuotaPeriodSummary: Equatable, Identifiable {
    let id: String
    let label: String
    let percentage: Double
    let resetsAt: Date?

    var roundedPercentage: Int { Int(percentage.rounded()) }
}

/// Provider-level display data shared by the sidebar status dock, its popover,
/// and the width-responsive text formatter. New providers extend this model
/// once instead of teaching each layout about bespoke window fallbacks.
struct QuotaProviderSummary: Equatable, Identifiable {
    let provider: QuotaProvider
    let displayName: String
    let compactName: String
    let aiKind: AIKind
    let periods: [QuotaPeriodSummary]
    let isStale: Bool

    var id: QuotaProvider { provider }
}

enum QuotaProvider: String, CaseIterable, Identifiable {
    case claude
    case codex
    case kimi
    case grok

    var id: Self { self }
}

enum QuotaPresentation {
    /// Produces only providers with at least one recognized real period.
    /// Settings are optional because non-UI formatters historically display
    /// every available provider, while the sidebar honors per-provider
    /// visibility.
    static func summaries(
        snapshot: QuotaSnapshot,
        settings: SettingsModel.Quota? = nil,
        freshness: QuotaFreshness = .fresh,
        grokState: GrokBillingLoadState = .disabled
    ) -> [QuotaProviderSummary] {
        QuotaProvider.allCases.compactMap { provider in
            guard settings.map({ isEnabled(provider, in: $0) }) ?? true else {
                return nil
            }
            let summary = summary(
                for: provider,
                snapshot: snapshot,
                freshness: freshness,
                grokState: grokState
            )
            return summary?.periods.isEmpty == false ? summary : nil
        }
    }

    static func summary(
        for provider: QuotaProvider,
        snapshot: QuotaSnapshot,
        freshness: QuotaFreshness = .fresh,
        grokState: GrokBillingLoadState = .disabled
    ) -> QuotaProviderSummary? {
        switch provider {
        case .claude:
            guard let usage = snapshot.claude else { return nil }
            let periods = periods(
                fiveHour: usage.fiveHour.map {
                    QuotaPeriodSummary(
                        id: "5h",
                        label: String(localized: "quota.period.fiveHour"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                },
                weekly: usage.sevenDay.map {
                    QuotaPeriodSummary(
                        id: "7d",
                        label: String(localized: "quota.tooltip.weekly"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                }
            )
            guard !periods.isEmpty else { return nil }
            return QuotaProviderSummary(
                provider: provider,
                displayName: "Claude",
                compactName: "Claude",
                aiKind: .claudeCode,
                periods: periods,
                isStale: false
            )
        case .codex:
            guard let usage = snapshot.codex else { return nil }
            let fiveHour = usage.windows.first(where: { $0.windowMinutes == 300 })
            let weekly = usage.windows.first(where: { $0.windowMinutes == 10080 })
            let periods = periods(
                fiveHour: fiveHour.map {
                    QuotaPeriodSummary(
                        id: "5h",
                        label: String(localized: "quota.period.fiveHour"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                },
                weekly: weekly.map {
                    QuotaPeriodSummary(
                        id: "7d",
                        label: String(localized: "quota.tooltip.weekly"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                }
            )
            guard !periods.isEmpty else { return nil }
            return QuotaProviderSummary(
                provider: provider,
                displayName: "Codex",
                compactName: "Cx",
                aiKind: .codex,
                periods: periods,
                isStale: freshness.codexIsStale
            )
        case .kimi:
            guard let usage = snapshot.kimi else { return nil }
            let periods = periods(
                fiveHour: usage.fiveHour.map {
                    QuotaPeriodSummary(
                        id: "5h",
                        label: String(localized: "quota.period.fiveHour"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                },
                weekly: usage.sevenDay.map {
                    QuotaPeriodSummary(
                        id: "7d",
                        label: String(localized: "quota.tooltip.weekly"),
                        percentage: $0.usedPercentage,
                        resetsAt: $0.resetsAt
                    )
                }
            )
            guard !periods.isEmpty else { return nil }
            return QuotaProviderSummary(
                provider: provider,
                displayName: "Kimi",
                compactName: "Km",
                aiKind: .kimi,
                periods: periods,
                isStale: freshness.kimiIsStale
            )
        case .grok:
            let usage: GrokBillingSnapshot
            let isStale: Bool
            switch grokState {
            case .available(let snapshot):
                usage = snapshot
                isStale = false
            case .stale(let snapshot):
                usage = snapshot
                isStale = true
            case .disabled, .loading, .unauthenticated, .unsupported, .unavailable:
                return nil
            }
            let periods = usage.periods.enumerated().map { index, period in
                QuotaPeriodSummary(
                    id: "grok-\(index)-\(period.kind)",
                    label: grokPeriodLabel(period.kind),
                    percentage: period.usedPercentage,
                    resetsAt: period.resetsAt
                )
            }
            guard !periods.isEmpty else { return nil }
            return QuotaProviderSummary(
                provider: provider,
                displayName: "Grok",
                compactName: "G",
                aiKind: .grok,
                periods: periods,
                isStale: isStale
            )
        }
    }

    static func periodText(for summary: QuotaProviderSummary) -> String {
        summary.periods
            .map { "\($0.label) \($0.roundedPercentage)%" }
            .joined(separator: summary.periods.count > 1 ? " / " : "")
    }

    static func isEnabled(
        _ provider: QuotaProvider,
        in settings: SettingsModel.Quota
    ) -> Bool {
        switch provider {
        case .claude: settings.showClaude
        case .codex: settings.showCodex
        case .kimi: settings.showKimi
        case .grok: settings.showGrok
        }
    }

    private static func grokPeriodLabel(_ kind: String) -> String {
        switch kind {
        case "weekly":
            return String(localized: "quota.tooltip.weekly")
        default:
            return kind.replacingOccurrences(of: "-", with: " ")
        }
    }

    private static func periods(
        fiveHour: QuotaPeriodSummary?,
        weekly: QuotaPeriodSummary?
    ) -> [QuotaPeriodSummary] {
        [fiveHour, weekly].compactMap { $0 }
    }
}

enum QuotaResponsiveLayout {
    enum Tier { case full, compact, dots }

    static func tier(forWidth width: CGFloat) -> Tier {
        switch width {
        case ..<300: return .dots
        case 300..<600: return .compact
        default: return .full
        }
    }

    static func format(_ snap: QuotaSnapshot, tier: Tier) -> String {
        switch tier {
        case .full: return formatFull(snap)
        case .compact: return formatCompact(snap)
        case .dots: return ""
        }
    }

    private static func formatFull(_ snap: QuotaSnapshot) -> String {
        QuotaPresentation.summaries(snapshot: snap)
            .map { "\($0.displayName) \(QuotaPresentation.periodText(for: $0))" }
            .joined(separator: " · ")
    }

    private static func formatCompact(_ snap: QuotaSnapshot) -> String {
        QuotaPresentation.summaries(snapshot: snap)
            .map { "\($0.compactName) \(QuotaPresentation.periodText(for: $0))" }
            .joined(separator: " · ")
    }
}
