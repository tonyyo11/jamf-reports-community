import SwiftUI

extension TrendsView {
    // MARK: AI insight

    /// macOS 27, opt-in: how the offered metrics moved over the selected range. The card
    /// hides itself while `ai.enabled` is off; the input is built only where it can show.
    @ViewBuilder
    var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspaceStore.demoMode) {
            TrendsAIInsightCard(
                trendStore: trendStore,
                benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
                edrAgentName: workspaceStore.edrAgentName,
                staleDays: workspaceStore.configState.staleRule.days,
                metrics: workspaceStore.availableMetrics,
                agentNames: workspaceStore.configuredAgentNames)
        }
    }
}

#if DEBUG
#Preview("Trends: Active devices hero") { trendsPreview(.activeDevices) }
#endif
