import SwiftUI
import NexusCore

/// In-app help for AI usage tracking. Shown from "Add Record", the quota editor, the toolbar
/// and the empty state. Written in English source text and localized like the rest of the UI.
struct AIUsageHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconTile(symbol: "questionmark.text.page", color: NX.accent, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("AI usage help")).font(NX.Font.sectionTitle)
                    Text(L("How to record usage honestly, so the numbers mean what they say.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: NX.Space.l) {
                    section(L("What this page does"), symbol: "sparkles", [
                        L("NEXUS keeps a local log of how you use AI tools. It never signs in to a provider, never reads browser data or tokens, and never calls private APIs."),
                        L("Allowed once, it reads the logs that Claude Code, Codex, Claude Desktop, Gemini CLI and Antigravity write on this Mac, offline and by itself. Manual and CSV entries stay separate."),
                        L("Websites, other devices and tools that keep no counts cannot be seen from here."),
                    ])
                    section(L("Prices"), symbol: "tag", [
                        L("Costs are what the same calls would cost through the API at list price. They are not a bill."),
                        L("Turn on price updates in the Prices tab and new models get their price without updating NEXUS. Until then a new model is estimated from the closest version. Estimates are marked “≈” and never added to the cost."),
                        L("Usage keeps the price that applied at its time. The Prices tab can value everything at today's prices instead."),
                        L("Click any model in the Prices tab to enter your own price; it always wins."),
                    ])
                    section(L("Official Limits"), symbol: "gauge.with.dots.needle.33percent", [
                        L("Some tools write down what the provider says about your limits. The overview shows the last statement, its age and when the limit starts again. It includes your other devices."),
                        L("Cost, what you really pay and limits are three different things. NEXUS never turns one into another."),
                    ])
                    section(L("Adding a record"), symbol: "square.and.pencil", [
                        L("Tool: the product name exactly as you want it grouped, for example the assistant or code model you use."),
                        L("Date: the day the usage happened. One record per tool per day keeps the charts readable."),
                        L("Requests, input tokens, output tokens, active minutes: copy them from the provider's usage or billing page, or from the tool's own export."),
                        L("Leave a field empty when you do not know it. Empty means “unknown”, which NEXUS shows as “—”. Do not type 0 unless the usage really was zero."),
                    ])
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L("Choosing the source"), systemImage: "tag").font(NX.Font.cardTitle)
                        ForEach(DataProvenance.allCases.filter { $0 != .simulated }, id: \.self) { p in
                            HStack(alignment: .top, spacing: 8) {
                                ProvenanceBadge(provenance: p).frame(width: 86, alignment: .leading)
                                Text(p.explanation).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text(L("Pick “Official” only for figures the provider itself reports. Numbers you counted yourself are “Local stats”; numbers you typed from memory are “Manual”."))
                            .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    section(L("Quotas and resets"), symbol: "gauge.with.dots.needle.67percent", [
                        L("Add a quota when a plan has a limit, such as messages per window or requests per month. Enter the limit and, if you know it, how much is used."),
                        L("Remaining quota is shown for figures marked “Official”, and for “Manual” or “Imported” ones with the note “by your entries”. Local token counts never imply what the provider will still allow."),
                        L("The reset schedule is only a reminder of when the provider resets the limit; NEXUS does not reset anything itself."),
                    ])
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L("Importing a CSV"), systemImage: "square.and.arrow.down").font(NX.Font.cardTitle)
                        Text(L("Columns, in this order (header row optional). Only date and tool are required; source defaults to “Imported”."))
                            .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                        Text("""
                        date,tool,requests,input_tokens,output_tokens,minutes,provenance,note
                        2026-12-01,Assistant A,42,18000,6000,35,official,
                        2026-12-01,Code Model C,,95000,21000,,localStatistics,from my editor log
                        """)
                        .font(NX.Font.monoSmall)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        Text(L("Dates use YYYY-MM-DD. Valid sources: official, localStatistics, manualEntry, imported, estimated, unknown. Invalid rows are skipped and counted, never guessed."))
                            .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    section(L("Privacy"), symbol: "lock.shield", [
                        L("Records stay in the NEXUS data folder on this Mac with owner-only permissions. Exports include them only when you export your configuration."),
                    ])
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 640)
    }

    private func section(_ title: String, symbol: String, _ paragraphs: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(NX.Font.cardTitle)
            ForEach(paragraphs, id: \.self) { p in
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(NX.textTertiary).frame(width: 4, height: 4).padding(.top, 7)
                    Text(p).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Reminder shown at the top of the record editor until the user dismisses it for good.
struct AIHelpReminder: View {
    var onOpen: () -> Void
    @Environment(AppContainer.self) private var container

    var body: some View {
        if container.settings.aiHelpDismissed {
            HStack {
                Spacer()
                Button(L("Help documentation"), action: onOpen).buttonStyle(.link).font(NX.Font.caption)
            }
            .padding(.horizontal, 20).padding(.top, 10)
        } else {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb").foregroundStyle(NX.accent).font(.system(size: 14, weight: .semibold))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Before you add a record, read the help documentation")).font(NX.Font.bodyMedium)
                    Text(L("Which numbers to enter, how to pick the source, and why an empty field is better than a guessed 0."))
                        .font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(L("Open Help Documentation"), action: onOpen).buttonStyle(.borderedProminent).controlSize(.small)
                        Button(L("Don't Remind Me Again")) { container.settingsStore.update { $0.aiHelpDismissed = true } }.controlSize(.small)
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
    }
}
